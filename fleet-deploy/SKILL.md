---
name: fleet-deploy
description: |
  Orchestrate several independent tickets in parallel, one unattended agent per Daytona cloud sandbox, each producing its own PR. The Daytona-primed fork of fleet-dispatch: sandboxes instead of git worktrees, SSH-in-a-pane instead of a local shell, pushed agent state instead of herdr's autodetect, and a mandatory teardown that verifies nothing is left billing. Use when the user wants a batch of tickets implemented in cloud sandboxes, says "deploy the fleet", or asks for fleet work that must not touch the local checkout.
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
---

# Fleet deploy

You are the orchestrator. You do not implement the tickets — you scope them, provision one
Daytona sandbox per ticket, attach each to a herdr pane, verify what comes back, and land it.

This is `fleet-dispatch` with the execution substrate swapped. **Read that skill for
anything not contradicted here** — ownership boundaries, brief writing, verification,
merge order, and tracker discipline are unchanged. This file covers only what differs, and
where it differs it wins.

The companion skill each spawned agent runs is `fleet-task` (implementation) or
`fleet-researcher` (planning). Both must be shipped into the sandbox; neither is there by
default.

## `main` is never yours to modify

One rule outranks everything else in this skill. It has no exceptions — not on any
harness, not in any repo, not for any urgency, not "just this once to check something":

**Never modify the `main` branch, and never do work in the checkout that is sitting on it.**

Concretely, none of these, ever:

- `git checkout main` / `git switch main` to do work, or to try something quickly
- any commit whose branch is `main`, `--amend` included
- `git push origin main`, or any push that fast-forwards or force-updates it
- `git pull`, `git merge`, or `git rebase` run in the primary checkout to move local `main`
- editing, generating, or deleting a file in the primary checkout's working tree
- `git stash`, `git reset`, `git clean`, or an install that rewrites a lockfile there

`main` advances exactly one way: **a pull request merges on the remote**, and your local
copy learns about it with `git fetch`. `git fetch` writes only to `refs/remotes/origin/*`
— it never moves the local `main` ref and never touches a working tree, which is why it is
the only main-related command any fleet skill runs. **Never `git pull`.**

Everything else follows from where a role writes:

| Role | Where it works | What it may write |
|---|---|---|
| Orchestrator (`fleet-planner`, `fleet-dispatch`, `fleet-review`) | the primary checkout | nothing in it — reads only; artifacts go to the scratch dir |
| Planning subagent (`fleet-researcher`) | the shared checkout | nothing in it — its assigned artifact file only |
| Implementation subagent (`fleet-task`) | its own worktree or sandbox | anything inside that isolated tree, on its own branch |

The user's primary checkout is their workspace, not the fleet's. A run that leaves a
modified file, a moved branch pointer, or a dirty index behind has broken something they
must notice and repair before they can work — and they may not notice.

### Read the latest `main` without checking it out

"Plan against latest `main`" does not mean switch to it. The checkout may be sitting on a
feature branch, may be behind, may be dirty — none of which you are permitted to change.
So fetch, then read `origin/main` by ref:

```sh
git fetch origin                       # safe: updates remote refs only
git rev-parse origin/main              # the SHA everything in this run is grounded on
git show origin/main:path/to/file      # file contents at latest main
git grep -n "<pattern>" origin/main    # search latest main
git log --oneline origin/main -20
git diff --stat origin/main...HEAD     # how the current checkout diverges, if at all
```

Record that `origin/main` SHA once and state it in your report. Facts read from the
working tree instead can be a colleague's uncommitted experiment, and a plan grounded on
one is wrong in a way nobody catches until an agent is already building against it.

When a task genuinely needs a real tree at `main` — a build, a test run, a tool that will
not read from stdin — do **not** check main out. Add a throwaway detached worktree, use
it, and remove it:

```sh
git worktree add -q --detach "$SCRATCH/main-ro" origin/main
# ... read-only use ...
git worktree remove "$SCRATCH/main-ro"
```

Detached means no branch is created and no branch pointer moves. Put it in the scratch
directory, never inside the repo, and remove it when done.

## What actually changes

| | fleet-dispatch | fleet-deploy |
|---|---|---|
| Isolation | `herdr worktree create` | Daytona sandbox, one per ticket |
| Where code lives | local worktree path | `~/work/repo` inside the sandbox |
| Agent state | herdr autodetect | **pushed** via `herdr pane report-agent` |
| Agent → orchestrator | agent calls `herdr agent prompt` | **watcher process** relays a stdout marker |
| Blast radius | your machine | disposable VM with a repo-scoped PAT |
| Cleanup risk | stale worktrees | **sandboxes that keep billing** |

## Autonomous run contract

Identical to `fleet-dispatch`: the approved preflight authorizes the whole batch through
provisioning, orchestration, tracker transitions, verification, landing, and cleanup. Do
not gate between phases.

Two additions specific to this skill, both of which must appear in the preflight:

- **Cost.** Enumerate the sandbox spend: `<N> sandboxes × <hours> × $0.332/hr` at 4 vCPU /
  8 GiB. A six-ticket batch running 90 minutes is about **$3**. Say the number.
- **Teardown is part of the run, not a courtesy.** A crashed orchestrator leaves VMs
  billing indefinitely. You may not report a run complete until you have re-listed
  sandboxes and seen the batch gone.

Do not poll subagents for progress. The push path (§5) is a watcher process, not the agent
itself, but from your side it behaves identically: you yield until something wakes you.
That includes shell loops: no `for`/`while` + `sleep` polling for result files or markers.
A loop holds your turn until it finishes, so pushes queue behind it; end your turn instead
and let the watcher wake you.

## Two systems, one boundary

**Daytona owns compute. herdr owns the pane. git/`gh` own version control.**

Route every sandbox lifecycle action through the `daytona` CLI, every pane and agent-state
action through `herdr`, and everything else through `git`/`gh`. Do not use `daytona` to
manage panes or `herdr` to manage sandboxes.

Three rules about the `daytona` CLI, all established by testing, all of which will cost you
an hour if you assume otherwise:

- **Use the CLI for lifecycle, the REST API for queries.** `daytona list` prints
  human-formatted text, not JSON. Anything you must parse — sandbox ids, state, the
  teardown check — goes through the API.
- **`daytona ssh NAME` accepts exactly one argument.** It cannot run a one-shot command.
  `daytona ssh NAME 'echo hi'` fails with `accepts 1 arg(s), received 2`. Its only use is
  attaching an interactive session to a herdr pane.
- **`daytona exec` swallows stdin.** A piped heredoc arrives as **0 bytes**, and it drops
  stdout lines too. Since every provisioning step here pipes something — secrets, a tar of
  skills, a brief — `daytona exec` is unusable for this skill.

So all scripted work goes through **`~/.fleet/sbx-launcher.sh`**, which mints a short-lived
SSH token from the API and execs raw `ssh` (PTY only when interactive, because forcing one
breaks piped stdin):

```sh
~/.fleet/sbx-launcher.sh fleet-<TICKET>                          # interactive
printf '%s' "$SECRET" | ~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cat > ~/.fleet-env'
```

**These helpers live outside this repo, so check for them before you provision anything.**
`~/.fleet/` is machine-local and `install-fleet` does not create it, which means a machine
that has the skill can still be missing everything the skill runs. Every path this skill
names must exist before the first `daytona create` — a sandbox provisioned against a
missing launcher is a sandbox you are paying for and cannot reach:

```sh
for f in sbx-launcher.sh env-keychain.sh watch-sandbox.sh; do
  [ -x "$HOME/.fleet/$f" ] || echo "MISSING ~/.fleet/$f"
done
```

If anything is missing, stop and tell the user which files and what they do. Do not
reconstruct them from memory and do not fall back to `daytona ssh`/`exec` — the three rules
above are why the launcher exists.

The CLI is also a version behind the API and prints a `Version mismatch` warning on every
call. Harmless, but filter it before parsing anything.

## Credentials

Never read a per-repo `.env`. Credentials are central:

```sh
eval "$(~/.fleet/env-keychain.sh)"     # preferred — Keychain-backed, no plaintext at rest
set -a; . ~/.fleet/env; set +a         # fallback — mode 600
```

This provides `DAYTONA_API_KEY`, `DEEPSEEK_API_KEY`, `SUBAGENT_GITHUB_PAT`.
`daytona login --api-key "$DAYTONA_API_KEY"` runs once per machine and writes a profile.

**Secrets go into a sandbox over stdin, never argv and never `daytona create -e`.** Argv is
visible in the sandbox's own process list, and `-e` values are readable back through the
API for the sandbox's lifetime.

**Never snapshot a sandbox that has had secrets written to it.** The credentials persist
into every child sandbox, and the snapshot may outlive your ability to delete it. Snapshots
are out of scope for this skill entirely — see the plan doc.

The PAT is fine-grained and repo-scoped: Contents RW, Pull requests RW, Metadata R. It
deliberately lacks Workflows, so **any ticket touching `.github/workflows/` will fail to
push** — say so in that ticket's brief. It also cannot enforce branch-scoped pushes;
compensate with a ruleset on `main` requiring PRs.

## Command reference

Verified against **herdr 0.8.0** and **daytona CLI v0.204.0**. Re-verify with
`herdr <group>` and `daytona <cmd> --help` if versions differ.

**Every line in this block was executed before it was written down, and that is the bar for
changing it.** A third-party CLI's `--help` tells you what its author intended, not what the
binary does: the two `daytona` rules above were each written from the help text first, and
each was wrong. When you amend this reference, run the command and paste from the real
result. If you cannot run it — no credentials, no sandbox, wrong machine — write it with a
leading `# UNVERIFIED:` comment rather than silently promoting a guess to documentation.

```sh
# --- sandbox lifecycle (CLI) ---
daytona create --name fleet-<TICKET> --snapshot daytona-large \
  --auto-stop 15 --auto-delete 180 --ttl 240 -l fleet=<batch> -l ticket=<TICKET>
daytona delete fleet-<TICKET>

# --- interactive attach, for the herdr pane only (single arg) ---
daytona ssh fleet-<TICKET>

# --- everything scripted: launcher, NOT `daytona ssh`/`exec` (see above) ---
~/.fleet/sbx-launcher.sh fleet-<TICKET> '<cmd>'
printf '%s' "$X" | ~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cat > ~/file'

# --- pane + agent state (herdr) ---
herdr pane split --current --direction right --no-focus
herdr pane rename <pane> "[queued] <TICKET> short name"
herdr pane run <pane> "<text>"                  # types text AND Enter
herdr pane send-keys <pane> enter               # REQUIRED after pane run into a TUI
herdr pane report-agent <pane> --source fleet-sbx --agent <kind> --state working|idle|blocked|unknown
herdr pane release-agent <pane> --source fleet-sbx --agent <kind>
herdr agent rename <pane> "sbx-<TICKET>"
herdr pane wait-output <pane> --regex "<pattern>" --source recent-unwrapped --timeout <ms>
herdr pane close <pane>
```

### Five things that will bite you

Every one of these was hit in testing. They are not hypothetical.

1. **herdr's autodetect does not fire over SSH.** A fully rendered agent TUI running
   through `daytona ssh` stays `agent: None, status: unknown` forever. You must call
   `herdr pane report-agent` or the pane is invisible to `herdr agent list` and to every
   monitoring call in this skill. This is load-bearing, not decorative.

2. **`herdr agent prompt` does not work on a sandbox pane.** It returns
   `agent_not_ready: … is no longer the pane foreground process`, because herdr checks the
   reported agent against the pane's real foreground process — which is `ssh`. Drive
   sandbox agents with `herdr pane run` + `herdr pane send-keys <pane> enter`. Reserve
   `agent prompt` for the *orchestrator's own* pane, which is where the watcher pushes.

3. **Bracketed paste eats the Enter.** `pane run` sends text and Enter together, but a TUI
   in bracketed-paste mode absorbs the newline — the text lands in the composer and sits
   there looking submitted. **Always** follow with an explicit `pane send-keys <pane> enter`.

4. **Launching the agent as the SSH command wedges the pane.** `daytona ssh X 'exec opencode'`
   never paints, and ctrl-c will not recover it; the pane has to be destroyed. Connect the
   shell first, then start the agent inside it. Two `pane run` calls, always.

5. **`wait-output` matches existing scrollback before it waits.** A marker left over from
   an earlier run in the same pane fires instantly and reports a handoff that never
   happened. Every run gets a unique nonce, minted by you, matched by the watcher.

## The tracker must reflect reality, continuously

Unchanged from `fleet-dispatch` — same states, same table, same rules: record the original
state before changing it, move to `In Progress` only after the agent is *confirmed*
running, change only `state` and `assignee`, never move to `Done` off an agent's claim,
and re-fetch to verify every write.

## 0. Before provisioning anything

Do everything `fleet-dispatch` §0 says — confirm the tickets are current, pick the base
deliberately, map the collisions, write the ownership table.

Then three checks specific to this substrate:

```sh
eval "$(~/.fleet/env-keychain.sh)"
daytona list                                    # auth works?
curl -sS -H "Authorization: Bearer $DAYTONA_API_KEY" https://app.daytona.io/api/sandbox
```

- **Nothing should already be running.** A leftover sandbox from a previous run is money
  burning. Deal with it before adding more.
- **Check the memory budget.** Tier 1 caps total memory at **10 GiB** — that is *one*
  4 vCPU / 8 GiB agent. A batch of six needs 48 GiB, which requires Tier 2. If
  `daytona create` returns `Total memory limit exceeded`, that is what happened; stop and
  tell the user rather than silently shrinking the fleet.
- **Seed the SSH host key once**, or an unattended pane hangs forever on a trust prompt:
  ```sh
  ssh-keyscan -t ed25519 ssh.app.daytona.io >> ~/.ssh/known_hosts
  ```

## 1. Declare ownership boundaries

Unchanged from `fleet-dispatch` §1. Sandboxes isolate the *filesystem*, not the *design*:
two agents can still redefine the same interface incompatibly, and their PRs will still
conflict. Name one owner per shared surface and one first lander.

## 2. Provision the sandboxes

One sandbox per ticket. **Always set all three guards** — they are the only thing standing
between a crashed orchestrator and a weekend of billing:

```sh
daytona create --name fleet-<TICKET> --snapshot daytona-large \
  --auto-stop 15 --auto-delete 180 --ttl 240 \
  -l fleet=<batch> -l ticket=<TICKET>
```

The labels are not decoration — they are how teardown (§8) finds every sandbox in the
batch, including ones you lost track of.

Then provision each, in this order. Secrets last-ish, and never before anything that could
snapshot:

```sh
# 1. agent CLI
~/.fleet/sbx-launcher.sh fleet-<TICKET> 'npm i -g opencode-ai'

# 2. skills — ship both; neither exists in the sandbox by default
tar czf - fleet-task fleet-researcher \
  | ~/.fleet/sbx-launcher.sh fleet-<TICKET> 'mkdir -p ~/.claude/skills && tar xzf - -C ~/.claude/skills'

# 3. secrets — stdin only
printf '%s\n' "export GITHUB_TOKEN='$SUBAGENT_GITHUB_PAT'" \
              "export DEEPSEEK_API_KEY='$DEEPSEEK_API_KEY'" \
  | ~/.fleet/sbx-launcher.sh fleet-<TICKET> 'umask 077; cat > ~/.fleet-env
      for f in ~/.bashrc ~/.zshrc; do grep -q fleet-env $f 2>/dev/null || echo "[ -f ~/.fleet-env ] && . ~/.fleet-env" >> $f; done'

# 4. repo + branch, cut from origin/main
~/.fleet/sbx-launcher.sh fleet-<TICKET> '. ~/.fleet-env; mkdir -p ~/work/artifacts; cd ~/work
  git clone -q https://x-access-token:$GITHUB_TOKEN@github.com/<owner>/<repo>.git repo
  cd repo && git remote set-url origin https://github.com/<owner>/<repo>.git
  git checkout -b <branch> origin/main'
```

**Reset the remote URL after cloning.** Otherwise the PAT is written into `.git/config`
and every later `git remote -v` — including in the agent's own transcript — leaks it.

Verify each sandbox before launching: right branch, right base SHA, egress alive.

```sh
~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cd ~/work/repo && git branch --show-current && git rev-parse --short HEAD
  curl -sS -o /dev/null -w "github=%{http_code}\n" -m 10 https://api.github.com'
```

Egress is worth checking explicitly: a sandbox with dead networking looks identical to a
healthy one until the agent has been failing silently for ten minutes.

## 3. Write the briefs

Follow `fleet-dispatch` §3 — shared `_common.md` plus one per ticket, in the local
scratchpad, never inside a repo.

Briefs live **locally**; ship each one into its sandbox outside the repo tree so a
YOLO-mode agent cannot commit it:

```sh
~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cat > ~/work/brief.md' < <local-brief-path>
```

Every brief additionally carries these sandbox-specific instructions, which the agent
cannot infer:

- The repo is at `~/work/repo`; artifacts go to `~/work/artifacts/<TICKET>.json`; the
  brief is at `~/work/brief.md`. Nothing outside `~/work/repo` may be committed.
- **You have no herdr.** Do not call `herdr` — it is not installed and never will be.
  Report by printing markers to stdout, exactly:
  - `@@FLEET STATE=working <nonce>@@` when you begin
  - `@@FLEET BLOCKED <nonce>@@` if you cannot proceed
  - `@@FLEET HANDOFF_READY <nonce>@@` when the PR is open and the artifact is written
- The nonce for this run is `<nonce>` — echo it back verbatim in every marker.
- **Never put data in a marker.** Paths and results go in the artifact file; the marker is
  a signal only.
- The `.github/workflows/` caveat, if the ticket goes anywhere near CI.

## 4. Launch

Two `pane run` calls per agent. Never one.

```sh
herdr pane split --current --direction right --no-focus     # -> result.pane.pane_id
herdr pane rename <pane> "[queued] <TICKET> short name"

herdr pane run <pane> "daytona ssh fleet-<TICKET>"          # 1. connect
# then, once the remote prompt appears:
herdr pane run <pane> ". ~/.fleet-env && cd ~/work/repo && opencode"   # 2. start agent
herdr pane send-keys <pane> enter
```

Starting the CLI is not assigning the work. The first prompt you submit into that agent
must name the skill, exactly as `fleet-dispatch` §7 requires:

```
Assignment: <TICKET> — <short name>. Ticket: <URL, or 'unavailable'>.
Use the fleet-task skill for <TICKET>. Brief: ~/work/brief.md.
Artifact: ~/work/artifacts/<TICKET>.json. Nonce: <nonce>.
Work autonomously; do not ask questions.
```

You tar `fleet-task` and `fleet-researcher` into the sandbox in §2 precisely so this line
resolves. Shipping the skill and then never telling the agent to use it buys nothing — and
on `opencode` it will not fire on its own, so the reference is what loads it. Add no setup
or verification steps beyond this: `fleet-task` §4 owns them, and forbids the dependency
install you would otherwise be tempted to prepend.

Then make it a real herdr agent — without this it is invisible:

```sh
herdr pane report-agent <pane> --source fleet-sbx --agent opencode --state working
herdr agent rename <pane> "sbx-<TICKET>"
```

Start the watcher, detached, with a freshly minted nonce — this is what replaces the
agent's ability to message you:

```sh
NONCE=$(openssl rand -hex 4)
nohup ~/.fleet/watch-sandbox.sh <pane> "$HERDR_PANE_ID" "sbx-<TICKET>" \
  "~/work/artifacts/<TICKET>.json" "$NONCE" > /tmp/watch-<TICKET>.log 2>&1 &
```

The same `$NONCE` must be in that ticket's brief. A watcher waiting on a nonce the agent
was never told is a watcher that will time out at the end of the run.

**Model.** There is no `ANTHROPIC_API_KEY` in the central env, so sandbox agents run
`opencode` on DeepSeek, not Claude Code on Opus. If an Anthropic key is added, prefer
`claude --dangerously-skip-permissions`; until then do not pretend the harness matches
`fleet-dispatch`'s.

**Permissions must be pre-granted.** opencode gates file access behind interactive
`Allow once / Allow always / Reject` dialogs, and an unattended agent parks on one
silently. Configure auto-approval before launch. Inside a disposable sandbox holding only a
repo-scoped PAT, broad auto-approval is the correct trade — that isolation is the entire
reason for running here instead of a local worktree.

Confirm every agent actually started before touching the tracker. `herdr agent list` shows
the pane's `cwd` as the **local** path, not the sandbox's, so it cannot tell you the agent
is in the right place. Verify inside instead:

```sh
~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cd ~/work/repo && git branch --show-current'
```

Then move the tickets to `In Progress`, restamp labels `[queued]` → `[running]`, and set
your own tab to `[deploy 0/<total>] <batch name>`.

## 5. Manage while they run

**Never poll.** Do not loop over `herdr agent list`, `pane read`, or the sandbox API to
discover whether work advanced. The watcher blocks server-side on `wait-output` and pushes
into your pane when something happens; that is the whole design, and it costs no tokens.
A hand-rolled shell loop (`for`/`while` + `sleep` + file or pane check) is polling too,
and it is worse: it occupies your turn, so any push queued during the loop is delivered
only after the loop ends. End your turn and wait for the wake-up.

Understand precisely what the push is, because it is not what `fleet-dispatch` does: the
sandboxed agent **cannot reach you**. It prints a marker to its own terminal. The watcher
sees it and calls `herdr agent prompt <your-pane>`, which types into your session and wakes
you. If you skip the watcher, the only way to learn anything is to poll — the one thing
this skill forbids.

Progress snapshots, the 10-cell bar, the settled definition, and the stage-tag label
lifecycle are all unchanged from `fleet-dispatch` §5, with one extra column worth
surfacing when a run drags: elapsed sandbox time, because it is money.

To send a running sandbox agent a correction, use the pane, not `agent prompt`:

```sh
herdr pane run <pane> "<one line>"
herdr pane send-keys <pane> enter
```

Confirm it landed by reading the pane; do not trust your own echo.

**A `blocked` state you did not push is probably a permission dialog.** The watcher reports
`Permission required` as blocked. Read the pane, answer with `send-keys`, and fix the
auto-approval config before the next batch rather than hand-clearing modals all run.

## 6. Verify — do not trust the report

Unchanged from `fleet-dispatch` §6: read PR metadata from `gh`, check the diff scope, check
each landmine, check the ownership boundary held. Report the SHA you read from `gh`, never
the one the agent told you.

Collect each artifact over SSH rather than reading it off the pane — the screen wraps and
pads long lines, which silently corrupts anything you scrape:

```sh
~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cat ~/work/artifacts/<TICKET>.json'
```

For a batch of more than two PRs, hand this to `fleet-review` as usual.

## 7. Land them

Entirely unchanged from `fleet-dispatch` §7 — this all happens locally against the remote
branches the agents pushed. Merge the first lander, rebase siblings one at a time, run lint
and typecheck between merges, grep for silently auto-merged duplicate declarations.

Sandboxes are irrelevant here, and by this point most should already be torn down.

## 8. Close the loop, then prove nothing is billing

Settle the tracker exactly as `fleet-dispatch` §8 requires.

Then tear down. **The order matters** — revoke access before destroying, so a sandbox that
fails to delete is at least not reachable:

```sh
herdr pane release-agent <pane> --source fleet-sbx --agent opencode
herdr pane close <pane>
curl -sS -X DELETE -H "Authorization: Bearer $DAYTONA_API_KEY" \
  "https://app.daytona.io/api/sandbox/<id>/ssh-access"
daytona delete fleet-<TICKET>
```

Before deleting any sandbox, confirm its work is actually safe — this is the destructive
step, and unlike a worktree there is no recovering it:

```sh
~/.fleet/sbx-launcher.sh fleet-<TICKET> 'cd ~/work/repo && git status --porcelain && git log --oneline origin/<branch>..HEAD'
```

Both must be empty. Uncommitted changes or unpushed commits mean unlanded work: stop, report
it, and leave that sandbox alone. Deleting it destroys the only copy.

**Then verify the batch is gone.** Four HTTP 200s are not proof; re-read the state:

```sh
curl -sS -H "Authorization: Bearer $DAYTONA_API_KEY" https://app.daytona.io/api/sandbox \
 | python3 -c "import sys,json;i=json.load(sys.stdin).get('items',[]);print('CLEAN' if not i else i)"
```

Also `pkill -f watch-sandbox.sh` for any watcher still blocked on a nonce that will never
arrive, and delete the local launcher/token files if you wrote any.

You have not finished the run until this check returns clean. Report the final sandbox
count and the approximate spend alongside what landed.

## Reporting to the user

As `fleet-dispatch`, plus two things that only exist here:

- **What it cost.** Sandbox-hours and approximate dollars.
- **What is still up, if anything.** If you left a sandbox alive because its work was
  unlanded, say so loudly and say what it costs per hour. A sandbox the user does not know
  about is the worst outcome this skill can produce.

Be explicit about the difference between "I verified this" and "the agent claimed this."
That distinction matters more here than locally: you cannot see the sandbox's filesystem
without asking it, and everything you know about the run arrived through a marker on a
screen.
