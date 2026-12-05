---
name: install-fleet
description: |
  Install the fleet-* skills into every AI coding harness present on this machine and reconcile herdr's per-harness agent-state integrations. Detects which agents are actually installed (Claude Code, Codex, OpenCode, droid, hermes, cursor, copilot, antigravity-cli), symlinks or copies the skills according to what each host supports, and installs or upgrades the herdr hooks that drive done/blocked detection. Doubles as a doctor that reports drift without changing anything. Use when setting up a new machine, after adding or renaming a fleet skill, when a harness cannot find a fleet skill, or when herdr agent status looks unreliable.
allowed-tools:
  - Bash
  - Read
---

# Install fleet

One command installs the fleet skills everywhere they belong and fixes herdr's
agent-state hooks. It reports drift by default and changes nothing until told to.

```sh
./install-fleet/scripts/fleet-install.sh            # doctor: report drift, exit 1 if any
./install-fleet/scripts/fleet-install.sh --apply    # fix it
```

Run the doctor first and show the user what drifted before applying. The output is
already user-readable; relay it rather than summarising it away.

## What it installs

**Skills.** Every `fleet-*/SKILL.md` in the repo — discovered by glob, never a hardcoded
list. A hardcoded list is exactly how `fleet-deploy` ended up missing from
`~/.claude/skills` while five siblings were present: the skill was added to the repo and
the README's `for` loop was not updated. Globbing makes that failure impossible.

**herdr integrations.** The per-harness hook scripts `herdr integration install <target>`
writes into each harness's own config. These push `agent_session_id` into herdr, which is
what makes the pane ↔ session join exact and drives the `done` / `blocked` detection the
fleet's push path waits on. **An outdated integration is degraded state reporting, not a
cosmetic version skew** — an orchestrator waiting on a stale harness can miss the very
transition it is blocked on.

These scripts are herdr-managed and carry a header saying so: *"managed by herdr;
reinstalling or updating the integration overwrites this file."* Never hand-edit one. The
skill only ever calls `herdr integration install`.

**Approval delegation (report only).** The doctor prints whether
`~/.config/fleet/delegation` exists and which supervisor it names (`fleet-dispatch`
§Delegated approvals), and flags an unknown approver or a group/world-writable file. It
never creates or edits that file: only the human turns delegation on.

## Harness table

| Key | Detected by | Skills dir | Mode |
| --- | --- | --- | --- |
| `claude` | `claude` on PATH | `~/.claude/skills` | symlink |
| `codex` | `codex` | `~/.codex/skills` | symlink |
| `opencode` | `opencode` | `~/.config/opencode/skills` | **copy** |
| `droid` | `droid` | `~/.factory/skills` | symlink |
| `hermes` | `hermes` | `~/.hermes/skills` | symlink |
| `cursor` | `cursor` | `~/.cursor/skills` | symlink |
| `copilot` | `copilot` | `~/.copilot/skills` | copy |
| `kimi` / `grok` | binary on PATH | harness skills dir | symlink |
| `antigravity` | `~/.gemini/config` exists | — (hooks only) | — |

A harness absent from this machine is skipped silently — the table is a superset, not a
requirement.

**OpenCode is the one that needs copies.** It does not follow symlinks in its skills
directory, so its skills are real trees that go stale the moment you edit the repo.
Copy-mode targets are therefore re-synced on every `--apply`, and the doctor diffs them
rather than merely checking they exist — a stale copy is indistinguishable from a fresh
one by presence alone.

**`antigravity-cli` is not the `gemini` binary.** They are different tools that share
`~/.gemini`, so it is detected by a directory rather than a binary on PATH. The directory
is `~/.gemini/config` — herdr's own precondition, which it refuses the install without.
`~/.gemini/antigravity-cli` is not a sufficient test: it can exist while the CLI itself is
not installed, which makes the doctor report a fixable problem that can never be fixed.

## Flags

| Flag | Effect |
| --- | --- |
| *(none)* | Doctor. Reports drift, changes nothing, exits 1 if drift found |
| `--apply` | Make the changes |
| `--only <key>` | One harness only |
| `--repo <path>` | A checkout other than the script's own repo |
| `--skills-only` / `--hooks-only` | Skip the other half |
| `--quiet` | Problems and summary only |

## What it deliberately will not do

- **It never deletes a stray.** Anything matching `fleet-*` in a skills directory that is
  not a skill in this repo is reported for a human to remove. A skills directory is not
  ours to garbage-collect, and one of these was a 30 KB `fleet-skills.zip` that could have
  been the only copy of something.
- **It never writes the delegation file**, not even with `--apply`.
- **It never touches a herdr-managed hook script directly** — only
  `herdr integration install`.
- **It does not install into `~/.agents/skills`.** That is the canonical shared store the
  harness dirs symlink into; fleet skills point at the live repo checkout instead, so that
  edits are immediately live in every host. Adding a second copy there would create two
  sources of truth.

## After it runs

Re-run the doctor. `--apply` reports what it changed; only a clean doctor pass proves the
result. If a harness still cannot see a skill, check that the host reads that directory at
all before re-running — the installer verifies placement, not discovery.
