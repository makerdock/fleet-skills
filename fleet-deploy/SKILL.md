---
name: fleet-deploy
description: |
  Orchestrate several independent tickets in parallel, one unattended cloud agent per ticket (Instabox box, or Devin Cloud session), each producing its own PR. The cloud fork of fleet-dispatch: a `devin --cloud` session on its own VM instead of a git worktree, a self-contained pasted prompt instead of a brief file, a watcher relaying a stdout marker instead of the agent calling herdr, and a macOS VM (`/platform macos` before the first message) for iOS work. Use when the user wants a batch of tickets implemented by cloud agents, says "deploy the fleet", or asks for fleet work that must not touch the local checkout.
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
---

# Fleet deploy

You are the orchestrator. You do not implement the tickets — you scope them, start one
Devin Cloud session per ticket from a herdr pane, verify what comes back, and land it.

This is `fleet-dispatch` with the execution substrate swapped. **Read that skill for
anything not contradicted here** — slicing, waves, the root branch, ownership boundaries,
verification, merge order, tracker discipline, and preapproved runs are unchanged. This
file covers only what differs, and where it differs it wins.

**Substrates.** This skill has two: **Devin Cloud** (everything below) and **Instabox**
(one cloud box per ticket via Shephrd `spawn_worker` or the `instabox` CLI — launch,
report-back, monitoring, cleanup and cost caps in [`instabox.md`](./instabox.md)). On
Instabox, where this file mentions the `devin` CLI, the watcher, markers, nonces or
panes, `instabox.md` replaces it; slicing, waves, ownership, verification, landing and the
`main` rules still apply. Pick with `.fleet` `deploy.substrate` (default: `instabox`
when a route is available).

Each session is prompted from [`../fleet-dispatch/devin-prompts.md`](../fleet-dispatch/devin-prompts.md):
one task shape per ticket, wrapped in the fleet envelope, with the Devin Cloud reporting
block. The session cannot read your disk, so that prompt is the whole assignment.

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
| Isolation | `herdr worktree create` | one Devin Cloud session (its own VM) per ticket |
| Where code lives | local worktree path | Devin's clone on the VM — you never see its filesystem |
| What you launch | the `task` recipe in the worktree's pane | `devin --cloud` in a split pane of your own tab |
| The assignment | a brief file the agent reads | **one self-contained pasted prompt** |
| Agent → orchestrator | agent calls `herdr agent prompt` | **watcher process** relays a stdout marker |
| OS | your machine | Linux by default; **macOS only if you pick it before the first message** |
| Cleanup risk | stale worktrees | **sessions that outlive the pane** |

No sandbox to provision, no secrets to ship, no SSH: Devin clones the repo and opens the
PR through the account's own GitHub integration. That is the point of this substrate — if
you find yourself writing provisioning steps, stop.

## Autonomous run contract

Identical to `fleet-dispatch`, including **§Preapproved runs**: when the user explicitly
preapproved the run in the invocation, post the preflight as a notice and proceed without
waiting. Otherwise the approved preflight authorizes the whole batch through launch,
orchestration, tracker transitions, verification, landing, and cleanup. Do not gate
between phases.

Three additions specific to this skill, all of which must appear in the preflight:

- **Session count and platform.** `<N> Devin Cloud sessions: <a> Linux, <b> macOS`, with
  the tickets that get macOS named. Do not quote a price you have not read from the
  account's usage page; say "billed to the Devin account" and leave it there.
- **Sessions outlive panes.** A cloud session keeps running on its VM after the terminal
  closes. Closing a pane is not teardown, and the report lists every session by URL.
- **The recipe line.** `Agent recipe: deploy = devin --cloud [--model <m>]`, with its
  provenance (`.fleet` `deploy.*`, or built-in default). The built-in default passes no
  `--model` and takes the account's default.

Do not poll subagents for progress. The push path (§5) is a watcher process, not the agent
itself, but from your side it behaves identically: you yield until something wakes you.
That includes shell loops: no `for`/`while` + `sleep` polling for result files or markers.
A loop holds your turn until it finishes, so pushes queue behind it; end your turn instead
and let the watcher wake you.

## Two systems, one boundary

**Devin owns the session and its VM. herdr owns the pane. git/`gh` own version control.**

Start, steer, and resume sessions through the `devin` CLI running in a herdr pane; do pane
and agent-state work through `herdr`; read everything about the result through `git`/`gh`.
You never reach into the VM to move the work along.

Check the prerequisites before launching anything:

```sh
devin auth status                       # must print "Logged in"
devin --help | grep -A1 -- '--cloud'    # the flag exists on this build
[ -x "$HOME/.fleet/watch-sandbox.sh" ] || echo "MISSING ~/.fleet/watch-sandbox.sh"
```

`~/.fleet/` is machine-local and `install-fleet` does not create it. If the watcher is
missing, stop and tell the user — do not reconstruct it from memory, and do not replace it
with a polling loop. If `devin auth status` is not logged in, ask the user to run
`devin auth login`; that is a credential, and it is theirs to supply.

## Command reference

Written against **devin 3000.12.43**. The `herdr` lines are carried over from the earlier
sandbox version of this skill, where they were executed on herdr 0.8.0; re-check them with
`herdr <group> --help` if your version differs.

**The bar for this block is that a line was executed before it was written down.** A CLI's
`--help` and its docs tell you what the author intended, not what the binary does. The
flags below were read from `devin --help` on this machine; the in-session slash commands
were read from <https://docs.devin.ai/cli/cloud.md> and **have not been run by this skill's
author**, so they carry `# UNVERIFIED`. The first time you run one, read the pane, and
replace the note with what actually happened.

```sh
# --- session lifecycle (devin CLI; flags verified from --help) ---
devin --cloud                               # interactive cloud REPL — the only form this skill launches
devin --cloud --model <model>               # same, pinning the model (from .fleet deploy.model)
devin --cloud -r <session-id-or-url>        # reattach to a session whose pane died
devin auth status

# --- inside the REPL, BEFORE the first message ---
# UNVERIFIED (docs only): /platform chooses the OS; it exists only when the org offers more than one
/platform macos
# UNVERIFIED (docs only): /repo chooses the repositories to clone
/repo
# UNVERIFIED (docs only): /rename <new title> renames the session
/rename <TICKET> <short name>

# --- pane + agent state (herdr) ---
herdr pane split --current --direction right --no-focus
herdr pane rename <pane> "[queued] <TICKET> short name"
herdr pane run <pane> "<text>"                  # types text AND Enter
herdr pane send-keys <pane> enter               # REQUIRED after pane run into a TUI
herdr pane read <pane> --source recent-unwrapped --lines 80
herdr agent prompt <pane> "<text>"              # atomic submit — needs herdr to have detected the agent
herdr pane report-agent <pane> --source fleet-sbx --agent devin --state working|idle|blocked|unknown
herdr pane report-metadata <pane> --source fleet --token fleet_parent=$HERDR_PANE_ID --token fleet_role=task
herdr pane close <pane>
```

Not in the reference on purpose: `devin --cloud -p` and `--prompt-file`. Both send the
first message immediately, and the OS and repositories can only be chosen **before** the
first message. One launch path — bare REPL, setup commands, then paste — works for every
ticket, so use it for every ticket.

### Six things that will bite you

1. **The platform is fixed by the first message.** Send the prompt on a Linux session and
   there is no switching it to macOS; you start a new session and the first one is waste.
   `/platform macos` goes first, and you read the pane to confirm it took (§4).

2. **The prompt you paste is in the scrollback.** `wait-output` matches existing output
   before it waits, so a prompt containing the assembled handoff marker fires the watcher
   the instant it is pasted. The prompt describes the marker in words and gives the nonce on
   its own line; the two are never adjacent. `devin-prompts.md` has the exact wording.

3. **Devin may rehearse the marker.** A plan line like "then I will print …" matches too.
   The prompt forbids it, and a `HANDOFF_READY` push is still only a claim: check
   `gh pr list --head <branch>` before believing it. No PR means a premature fire — mint a
   **new** nonce, send it to the session, and restart the watcher on it.

4. **A cloud session can ask to use your machine.** A session opened with `devin --cloud`
   may request to run commands or edit files locally, and the CLI connects your machine
   when it does. That is the user's primary checkout. The prompt tells the agent never to
   ask; if a pane shows such a request anyway, **deny it**, and never launch with
   `--permission-mode dangerous` — on this substrate that flag is how a cloud agent gets
   write access to the checkout this skill exists to protect.

5. **Bracketed paste eats the Enter.** `pane run` sends text and Enter together, but a TUI
   in bracketed-paste mode absorbs the newline — the text sits in the composer looking
   submitted. Always follow with `pane send-keys <pane> enter`, then read the pane.

6. **A dead pane is not a dead session.** If the pane or the CLI dies, the work continues
   on the VM. Reattach with `devin --cloud -r <session>` in a fresh pane and restart the
   watcher with the **same** nonce; do not start a second session for the ticket.

## The tracker must reflect reality, continuously

Unchanged from `fleet-dispatch` — same states, same table, same rules: record the original
state before changing it, move to `In Progress` only after the session is *confirmed*
working, change only `state` and `assignee`, never move to `Done` off an agent's claim,
and re-fetch to verify every write.

## 0. Before launching anything

Do everything `fleet-dispatch` §0–§3 says — slice, build the graph, plan the waves, create
the run's root branch `fleet/<batch-slug>`, confirm the tickets are current.

Then decide, per ticket, **which OS it needs**. macOS when the work or its verification
needs Apple's toolchain:

- a native iOS/macOS target — Swift, SwiftUI, an `.xcodeproj`/`.xcworkspace`
- a React Native or Expo ticket that touches `ios/`, a native module, pods, or signing
- any ticket whose definition of done includes a build or a run in the iOS Simulator

Everything else — JS-only changes in a mobile repo included — runs on the default Linux
VM, which starts faster. Write the choice next to each ticket in the preflight. Do not put
an iOS ticket on Linux because macOS was unavailable; that ticket waits (§4).

## 1. Declare ownership boundaries

Unchanged from `fleet-dispatch` §4. Separate VMs isolate the *filesystem*, not the
*design*: two agents can still redefine the same interface incompatibly, and their PRs will
still conflict. Name one owner per shared surface and one first lander.

## 2. Nothing to provision

There is no step here, and that is deliberate. No worktree, no sandbox, no secrets, no
skill tarball. The branch is created by the agent on its VM, cut from `origin/<root>`, as
the prompt instructs. Go to §3.

## 3. Write the prompts

One prompt per ticket, saved to `$SCRATCH/prompts/<TICKET>.md` — never inside a repo.

Build each from [`../fleet-dispatch/devin-prompts.md`](../fleet-dispatch/devin-prompts.md):
pick the task shape, fill every bracket, wrap it in the fleet envelope, and close with the
**Devin Cloud** reporting block. Because nothing on your disk is visible to the VM:

- **Everything is inline.** The ticket's acceptance criteria, the ownership table, the
  `## Touches` list, the landmines, what earlier waves landed and in which commit. A path
  to a brief on your machine is a dead reference.
- **Verification commands stay in.** Unlike a local brief, a cloud prompt names the real
  build/test/typecheck commands from the repo's `AGENTS.md` or CI config. The VM has a full
  environment; a session with no command to run stops at "should work".
- **The base branch is the root branch.** `Base branch: fleet/<batch-slug>`; the PR goes
  into it, never into `main`. Ask for `gh pr view --json baseRefName` in the final message.
- **`fleet-task`'s rules ride along only where they still apply.** The agent has no herdr,
  no report file, and no worktree, so do not tell it to "use the fleet-task skill" unless
  the repo itself carries that skill on the base branch. The envelope already states scope,
  ownership, one PR, and the base branch — the parts of `fleet-task` that matter here.
- **On macOS, the simulator is allowed.** `fleet-task`'s ban on visual QA protects the
  user's local machine. A macOS session has its own Simulator; say so, and ask for a
  screenshot or recording in the PR when the ticket changes a screen.
- **The nonce.** Mint one per ticket (`openssl rand -hex 4`), put it on its own
  `Nonce:` line, and never next to the marker words (bite #2).

Before launching, grep your own prompt — this must print nothing:

```sh
grep -nE '@@FLEET (HANDOFF_READY|BLOCKED) [0-9a-f]{8}' "$SCRATCH/prompts/<TICKET>.md"
```

## 4. Launch

Same order for every ticket. Each step is read back from the pane before the next.

```sh
herdr pane split --current --direction right --no-focus     # -> result.pane.pane_id
herdr pane rename <pane> "[queued] <TICKET> short name"

# 1. start the cloud REPL — bare. No prompt, no -p, no --prompt-file.
herdr pane run <pane> "devin --cloud"                       # add --model <m> if .fleet pins one
herdr pane read <pane> --source recent-unwrapped --lines 40 # wait until the composer is up

# 2. macOS tickets ONLY — before anything else is typed into the session
herdr pane run <pane> "/platform macos"
herdr pane send-keys <pane> enter
herdr pane read <pane> --source recent-unwrapped --lines 40 # must show macOS as the platform

# 3. paste the full prompt
herdr agent prompt <pane> "$(cat "$SCRATCH/prompts/<TICKET>.md")"

# 4. stamp the parent (fleet-dispatch §7): the pane sits in your tab, but it is a task agent
herdr pane report-metadata <pane> --source fleet \
  --token fleet_parent=$HERDR_PANE_ID --token fleet_role=task
```

**Step 2 is the one that cannot be redone.** After `/platform macos`, read the pane:

- It shows macOS selected → continue.
- It opened a picker instead of taking the argument → choose macOS with `send-keys`
  (arrow keys, then `enter`) and read again.
- It says the command is unknown, or offers no macOS option → the organization does not
  offer macOS VMs to this account. **Do not send the prompt.** Close the pane, leave the
  ticket in its original tracker state, and report it; an iOS ticket built on Linux
  produces a PR nobody can trust.

If the REPL offers a repository choice, or does not show `<owner>/<repo>` as the session's
repository, run `/repo` and select it the same way before step 3. Naming the repository
and the base branch in the prompt is still required either way.

If `herdr agent prompt` returns `agent_not_ready` (herdr has not detected the agent in
that pane), fall back to the two-call form and declare the agent yourself:

```sh
herdr pane run <pane> "$(cat "$SCRATCH/prompts/<TICKET>.md")"
herdr pane send-keys <pane> enter
herdr pane report-agent <pane> --source fleet-sbx --agent devin --state working
```

Either way, **read the pane and confirm the prompt was submitted** — text in the composer
is not a running session. Then record the session's id or URL from the pane
(`devin-<hex>` / `https://app.devin.ai/sessions/…`) next to the ticket. You need it to
reattach (bite #6) and for the final report. A session you cannot name is one you cannot
account for.

Start the watcher, detached, on that ticket's nonce:

```sh
nohup ~/.fleet/watch-sandbox.sh <pane> "$HERDR_PANE_ID" "devin-<TICKET>" \
  "branch <branch>" "$NONCE" > "$SCRATCH/watch-<TICKET>.log" 2>&1 &
```

The fourth argument is only echoed back in the push; there is no artifact file on this
substrate — the PR is the artifact.

Then move the tickets to `In Progress`, restamp labels `[queued]` → `[running]`, and set
your own tab to `[deploy 0/<total>] <batch name>`.

**If a session refuses to start** — a concurrency cap, a usage limit, an auth failure —
stop launching and tell the user which tickets did not start. Do not quietly run a smaller
fleet, and do not fall back to local worktrees: the user chose this skill so the work
would stay off their machine.

## 5. Manage while they run

**Never poll.** Do not loop over `herdr agent list` or `pane read` to discover whether
work advanced. The watcher blocks server-side on `wait-output` and pushes into your pane
when the marker appears; that is the whole design, and it costs no tokens. A hand-rolled
shell loop is polling too, and worse: it occupies your turn, so a push queued during the
loop is delivered only after it ends. End your turn and wait for the wake-up.

The cloud agent **cannot reach you**. It prints a marker in its final message; the CLI
streams that into the pane; the watcher sees it and calls `herdr agent prompt <your-pane>`.
Skip the watcher and the only way to learn anything is to poll.

Progress snapshots, the 10-cell bar, the settled definition, and the stage-tag label
lifecycle are unchanged from `fleet-dispatch` §8.

To send a running session a correction, type into its pane — `herdr agent prompt <pane>
"<one line>"`, or `pane run` + `send-keys enter` — and confirm it landed by reading the
pane; do not trust your own echo.

**A `blocked` state you did not push is probably a prompt on the pane** — most often a
request to use your local machine (bite #4). Read it. Deny local access; answer anything
else from the ticket, or pass it to the user if it is a product decision.

## 6. Verify — do not trust the report

Unchanged from `fleet-dispatch` §9: read PR metadata from `gh`, check the diff scope,
check each landmine, check the ownership boundary held. Report the SHA you read from `gh`,
never the one the agent told you.

```sh
gh pr list --head <branch> --state all --json number,baseRefName,headRefOid,url
```

`baseRefName` must be the root branch. A PR into `main` is retargeted
(`gh pr edit <n> --base <root>`) before anything else happens to it.

Everything in the session's final message — test output, screenshots, "all green" — is a
claim. You cannot see the VM, so the PR diff and CI are your only first-hand evidence. For
a batch of more than two PRs, hand this to `fleet-review`, which runs its own macOS device
pass on iOS frontend PRs.

## 7. Land them

Entirely unchanged from `fleet-dispatch` §10 — this happens against the remote branches
the sessions pushed. Merge the first lander into the root branch, handle siblings one at a
time, run lint and typecheck between merges, grep for silently auto-merged duplicate
declarations. The run ends with one root → `main` PR that you do not merge.

## 8. Close the loop, then account for every session

Settle the tracker exactly as `fleet-dispatch` §11 requires.

Then, per ticket, in this order:

1. **Confirm the work is on GitHub.** The PR exists, its head SHA is the one you verified,
   and it is merged into the root branch or deliberately left open. A session whose work
   never reached a PR holds the only copy — leave it alone and report it.
2. **Tell the session it is finished**, so it does not keep working on a merged branch:
   `herdr agent prompt <pane> "This ticket is complete. Stop here and do nothing further."`
3. **Close the pane**: `herdr pane close <pane>`.
4. **Stop its watcher** if it is still waiting: `pkill -f "watch-sandbox.sh <pane>"`.

Closing the pane does not end the session, and this skill has no verified CLI command that
does: `devin --help` lists `devin rm` ("Delete a session by id or name") without saying
whether it applies to cloud sessions, so do not run it on a guess. Put every session URL
in the report and say plainly that the user can archive them in the Devin web app.

## Reporting to the user

As `fleet-dispatch`, plus what only exists here:

- **Every session, by URL**, with its ticket, platform (Linux/macOS), and outcome.
- **What is still open.** A session left alone because its work was unlanded, or a ticket
  that never started because macOS was unavailable or a limit was hit — say so at the top.
- **Any `# UNVERIFIED` line you ran**, and what it actually did, so the reference can be
  corrected.

Be explicit about the difference between "I verified this" and "the agent claimed this."
That distinction matters more here than locally: you cannot see the VM's filesystem, and
everything you know about the run arrived as text on a screen or as a PR on GitHub.
