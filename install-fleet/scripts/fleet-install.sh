#!/usr/bin/env bash
# Install the fleet-* skills into every agent harness present on this machine,
# and reconcile herdr's per-harness agent-state integrations.
#
# Reports drift by default; only changes anything with --apply.
# Targets bash 3.2 (macOS system bash): no associative arrays, no ${var,,}.

set -u

VERSION="1.0.0"
APPLY=0
QUIET=0
ONLY=""
SKIP_SKILLS=0
SKIP_HOOKS=0
REPO=""

usage() {
  cat <<'USAGE'
fleet-install — install fleet skills + herdr integrations across every local harness

Usage:
  fleet-install.sh [--apply] [--only <harness>] [--repo <path>]
                   [--skills-only | --hooks-only] [--quiet]

  (no flags)      Doctor mode. Reports drift, changes nothing. Exit 1 if drift.
  --apply         Make the changes.
  --only <k>      Restrict to one harness key (claude, codex, opencode, ...).
  --repo <path>   fleet-skills checkout. Default: this script's repo.
  --skills-only   Skip herdr integration reconciliation.
  --hooks-only    Skip skill installation.
  --quiet         Only print problems and the summary.
USAGE
}

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) APPLY=1 ;;
    --quiet) QUIET=1 ;;
    --only) ONLY="${2:-}"; shift ;;
    --repo) REPO="${2:-}"; shift ;;
    --skills-only) SKIP_HOOKS=1 ;;
    --hooks-only) SKIP_SKILLS=1 ;;
    -h|--help) usage; exit 0 ;;
    --version) echo "$VERSION"; exit 0 ;;
    *) echo "unknown flag: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# --- repo root -------------------------------------------------------------
if [ -z "$REPO" ]; then
  SELF_DIR=$(cd "$(dirname "$0")" && pwd)
  REPO=$(cd "$SELF_DIR/../.." && pwd)
fi
if [ ! -d "$REPO" ]; then
  echo "fleet-install: repo not found: $REPO" >&2; exit 2
fi

# Skills are whatever fleet-*/SKILL.md exists in the repo. Never a hardcoded
# list — that is exactly how fleet-deploy went missing from ~/.claude/skills.
SKILLS=""
for d in "$REPO"/fleet-*/; do
  [ -f "$d/SKILL.md" ] || continue
  SKILLS="$SKILLS $(basename "$d")"
done
# install-fleet does not match the fleet-* glob, so it would never install
# itself and could not be invoked from any harness. Add it explicitly.
[ -f "$REPO/install-fleet/SKILL.md" ] && SKILLS="$SKILLS install-fleet"
SKILLS=$(echo "$SKILLS" | tr ' ' '\n' | grep -v '^$' | sort | tr '\n' ' ')
if [ -z "$SKILLS" ]; then
  echo "fleet-install: no fleet-*/SKILL.md found under $REPO" >&2; exit 2
fi

# --- harness table ---------------------------------------------------------
# key | cli | skills dir (empty = harness has no skills dir) | link|copy | herdr integration target
#
# link/copy is not cosmetic: OpenCode does not follow symlinks in its skills
# directory, so it needs real copies that must be re-synced after every edit.
harness_table() {
  cat <<TABLE
claude|claude|$HOME/.claude/skills|link|claude
codex|codex|$HOME/.codex/skills|link|codex
opencode|opencode|$HOME/.config/opencode/skills|copy|opencode
droid|droid|$HOME/.factory/skills|link|droid
hermes|hermes|$HOME/.hermes/skills|link|hermes
cursor|cursor|$HOME/.cursor/skills|link|cursor
copilot|copilot|$HOME/.copilot/skills|copy|copilot
antigravity|dir:$HOME/.gemini/config||-|antigravity-cli
kimi|kimi|$HOME/.kimi-code/skills|link|kimi
grok|grok|$HOME/.grok/skills|link|grok
TABLE
}

# A harness is present if its CLI is on PATH, or — for tools with no binary of
# their own on PATH — if the directory named by a "dir:" detector exists.
present() {
  case "$1" in
    dir:*) [ -d "${1#dir:}" ] ;;
    *) command -v "$1" >/dev/null 2>&1 ;;
  esac
}

DRIFT=0
ADVISORY=0
CHANGED=0
note()  { [ "$QUIET" = 1 ] || printf '%s\n' "$*"; }
warn()  { printf '%s\n' "$*"; }
drift() { DRIFT=$((DRIFT+1)); printf '%s\n' "$*"; }
# Advisory: a real problem that --apply deliberately will not touch. Counted
# apart from DRIFT so the summary never tells you to re-run --apply for
# something --apply refuses to do.
advise() { ADVISORY=$((ADVISORY+1)); printf '%s\n' "$*"; }
did()   { CHANGED=$((CHANGED+1)); printf '%s\n' "$*"; }

# --- skills ----------------------------------------------------------------
install_skills() {
  note "== skills =="
  note "repo:   $REPO"
  note "skills: $SKILLS"
  note ""

  while IFS='|' read -r key cli dir mode target; do
    [ -n "$key" ] || continue
    [ -z "$ONLY" ] || [ "$ONLY" = "$key" ] || continue
    present "$cli" || continue
    if [ -z "$dir" ]; then
      note "$key: no skills directory for this harness — skipped"
      continue
    fi

    if [ ! -d "$dir" ]; then
      if [ "$APPLY" = 1 ]; then
        mkdir -p "$dir" && did "$key: created $dir"
      else
        drift "$key: DRIFT $dir does not exist (would create)"
      fi
    fi

    for s in $SKILLS; do
      src="$REPO/$s"
      dst="$dir/$s"
      if [ "$mode" = "link" ]; then
        if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
          note "  $key/$s ok (link)"
          continue
        fi
        if [ "$APPLY" = 1 ]; then
          rm -rf "$dst" && ln -sfn "$src" "$dst" && did "  $key/$s linked"
        elif [ -e "$dst" ]; then
          drift "  $key/$s DRIFT wrong target or not a symlink (would relink)"
        else
          drift "  $key/$s DRIFT missing (would link)"
        fi
      else
        # copy mode: always re-sync, a stale copy looks identical to a fresh one
        if [ -d "$dst" ] && [ ! -L "$dst" ] && diff -rq "$src" "$dst" >/dev/null 2>&1; then
          note "  $key/$s ok (copy, in sync)"
          continue
        fi
        if [ "$APPLY" = 1 ]; then
          rm -rf "$dst" && cp -R "$src" "$dst" && did "  $key/$s copied"
        elif [ -e "$dst" ]; then
          drift "  $key/$s DRIFT copy is stale (would re-sync)"
        else
          drift "  $key/$s DRIFT missing (would copy)"
        fi
      fi
    done

    # strays: anything matching fleet-* that is not a skill we install
    for e in "$dir"/fleet-*; do
      [ -e "$e" ] || continue
      b=$(basename "$e")
      case " $SKILLS " in
        *" $b "*) ;;
        *) advise "  $key: STRAY $e (not a fleet skill — remove by hand)" ;;
      esac
    done
  done <<< "$(harness_table)"
}

# --- herdr integrations ----------------------------------------------------
# These are herdr-managed hook scripts inside each harness's own config. They
# push agent_session_id into herdr, which is what makes pane<->session identity
# exact and drives the done/blocked detection the fleet's push path waits on.
# An outdated one is degraded state reporting, not a cosmetic version skew.
install_hooks() {
  note ""
  note "== herdr integrations =="
  if ! command -v herdr >/dev/null 2>&1; then
    note "herdr not on PATH — skipped"
    return
  fi

  status=$(herdr integration status 2>/dev/null)
  if [ -z "$status" ]; then
    warn "herdr integration status returned nothing — skipped"
    return
  fi

  while IFS='|' read -r key cli dir mode target; do
    [ -n "$key" ] || continue
    [ -z "$ONLY" ] || [ "$ONLY" = "$key" ] || continue
    present "$cli" || continue

    line=$(printf '%s\n' "$status" | grep "^$target: " | head -1)
    [ -n "$line" ] || continue
    state=${line#*: }

    case "$state" in
      current*)
        note "  $key ok ($target ${state})" ;;
      *)
        if [ "$APPLY" = 1 ]; then
          if herdr integration install "$target" >/dev/null 2>&1; then
            did "  $key installed/upgraded $target integration"
          else
            warn "  $key FAILED to install $target integration"
          fi
        else
          drift "  $key DRIFT $target is ${state%% (*} (would install)"
        fi ;;
    esac
  done <<< "$(harness_table)"
}

# --- approval delegation ---------------------------------------------------
# The human's standing word that a supervisor agent may approve fleet runs
# (fleet-dispatch §Delegated approvals). Reported, never created or edited:
# only the human writes it.
report_delegation() {
  f="${XDG_CONFIG_HOME:-$HOME/.config}/fleet/delegation"
  note ""
  note "== approval delegation =="
  if [ ! -e "$f" ]; then
    note "  off (no $f) — runs wait for the human"
    return
  fi
  approver=$(sed -n 's/^approver:[[:space:]]*//p' "$f" | head -1 | tr -d '[:space:]')
  case "$approver" in
    shephrd-workspace-agent)
      note "  on: approver = $approver ($f)" ;;
    "")
      advise "  ADVISORY $f has no approver: line — runs treat delegation as off" ;;
    *)
      advise "  ADVISORY $f names unknown approver '$approver' — runs treat delegation as off" ;;
  esac
  if [ -n "$(find "$f" -perm -g+w -o -perm -o+w 2>/dev/null)" ]; then
    advise "  ADVISORY $f is writable by group/others — chmod 600 it"
  fi
}

[ "$SKIP_SKILLS" = 1 ] || install_skills
[ "$SKIP_HOOKS" = 1 ]  || install_hooks
report_delegation

echo ""
if [ "$APPLY" = 1 ]; then
  echo "applied $CHANGED change(s). re-run without --apply to verify."
  [ "$ADVISORY" -gt 0 ] && echo "$ADVISORY item(s) need a human — see STRAY / ADVISORY above."
  exit 0
fi
if [ "$DRIFT" -gt 0 ]; then
  echo "doctor: $DRIFT fixable problem(s). re-run with --apply to fix."
  [ "$ADVISORY" -gt 0 ] && echo "        $ADVISORY item(s) need a human — --apply will not touch them."
  exit 1
fi
if [ "$ADVISORY" -gt 0 ]; then
  echo "doctor: install is correct. $ADVISORY item(s) need a human — --apply will not touch them."
  exit 1
fi
echo "doctor: clean."
exit 0
