---
name: fleet-dispatch
description: |
  Orchestrate several independent tickets in parallel, one Claude Code Opus agent in YOLO mode per herdr worktree, each producing its own PR. Covers dispatch, ownership boundaries, monitoring, verifying what agents claim, keeping Linear ticket statuses current through the run, merge-order strategy, and cleanup. Use when the user wants multiple tickets/issues implemented at once, asks to "spawn agents for these", or hands over a batch of ready tickets.
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
---

# Fleet dispatch

You are the orchestrator. You do not implement the tickets — you scope them, dispatch one agent per ticket into its own worktree, verify what comes back, and land it.

The companion skill `fleet-task` is what each spawned agent runs. Keep the two in sync: this skill decides *what* goes in a brief, that one defines *how* the agent behaves.

## Autonomous run contract

Treat the approved preflight as authorization to carry the named implementation batch
through scoping, worktree creation, agent orchestration, tracker transitions,
verification, landing, and safe cleanup. Do not ask for permission between phases, per
ticket, when an agent reports back, or after routine status updates, and do not turn
progress snapshots into “continue?” gates.

Before launching, make one concise preflight request that enumerates every ticket and
the intended worktree, unattended-agent, commit, push, PR, tracker, review, merge, and
cleanup actions. Obtain every explicit approval required by repository or safety rules
for those enumerated changes in that single request. Once granted, continue autonomously
until the fleet reaches a terminal outcome. Ask again only when an action falls outside
that approved batch, is destructive or irreversible beyond the documented safe cleanup,
needs a credential, requires a material product decision, or is otherwise subject to a
new explicit-approval rule. Batch related approval needs together instead of interrupting
once per step.

Do not poll subagents for progress. Every `fleet-task` reports completion or a blocker by
writing the durable report and pushing a message to the orchestrator pane, so after launch,
yield or do other useful orchestration work until an agent reports back. Do not repeatedly
read panes, agent status, report files, worktrees, or PR lists to discover whether work
advanced. On a pushed message, read the durable report and perform one-shot verification
of the reported state. Use a bounded wait only to confirm an immediate transition you just
caused, such as launch or prompt delivery; never use waits as progress monitoring.

## herdr owns the fleet

Every workspace, worktree, pane, agent, message, wait and notification goes through `herdr` — never a raw `tmux` command, never a hand-rolled `git worktree add`, never a polling loop you wrote yourself. herdr is the thing that knows which pane an agent lives in and what state it is in; going around it produces worktrees it cannot see and panes it cannot address.

**The one deliberate exception is version control.** herdr has no equivalent for `status`, `log`, `rebase`, `commit`, `push`, or pull requests, so those stay on `git` and `gh`. Use herdr to decide *where* work happens and git/`gh` to decide *what* the work is. Do not try to route VCS through herdr; it will not work.

### The installed binary is the authority

herdr's surface changes between versions and this file goes stale. Before your first
control command, confirm you are inside herdr and print the real CLI:

```sh
test "${HERDR_ENV:-}" = 1        # not 1 → you are not in a herdr pane; stop
herdr --version
herdr --skill                    # herdr's own, always-current agent skill — read it
herdr agent                      # a group with no subcommand prints its subcommands
```

Never run bare `herdr` for discovery — it launches or attaches the TUI.

**Everything already returns JSON. There is no `--json` flag** — passing one is a usage
error (`usage: herdr agent list`), not a no-op. Parse the JSON that comes back; do not
invent ids.

**A wrong command group fails quietly.** `herdr wait …` prints `unknown command: wait`
to stderr and nothing else. If you pipe it or ignore stderr you will read the empty
output as "nothing to report" and carry on against a command that never ran. Check
stderr and exit status on every herdr call whose result you are about to act on.

### Command reference

Verified against **herdr 0.8.0**. Re-verify with `herdr <group>` if the version differs.

```sh
# Who and where am I — every pane gets these in its environment, no call needed
echo $HERDR_PANE_ID $HERDR_WORKSPACE_ID $HERDR_TAB_ID
herdr pane current --current                     # same, as JSON

# Worktrees (each create makes its own workspace + tab + root pane)
herdr worktree list --workspace <ws>
herdr worktree create --workspace <src-ws> --branch <branch> --base origin/main \
  --label "[queued] <TICKET> short name" --no-focus
herdr worktree remove --workspace <ws>           # never --force
```

`<TICKET>` is mandatory in the visible Herdr label: use the available Linear
identifier (for example, `CAP-331`) or GitHub issue number (for example, `#184`)
before the short name. This lets a human identify the assignment directly from
the Herdr workspace/terminal list without opening the agent transcript. For the
whole run the label also carries a bracketed stage tag as its first token —
`[queued]`, `[running]`, `[review]`, `[blocked]`, `[done]`, `[failed]` — kept
current per §5, so the list doubles as a live status board:
`[review] CAP-331 retry queue`.

Before creating a worktree, resolve the assignment identity. Pass the identifier
and its direct Linear or GitHub issue URL to the agent whenever either exists.
If both exist, pass both and put the Linear identifier first in the label. A
local-only issue has no remote identifier: label it with its local issue number
(for example, `01`) and explicitly say `Remote ticket: unavailable` in the
prompt. Never invent an ID or URL.

`worktree create` returns `result.{workspace,tab,root_pane,worktree}`. Parse the
values you need — `root_pane.pane_id` and `worktree.path`, plus `workspace.workspace_id`
(cleanup) and `tab.tab_id` (stage renames):

```sh
herdr worktree create ... | python3 -c \
 "import sys,json; r=json.load(sys.stdin)['result']; \
  print(r['root_pane']['pane_id'], r['worktree']['path'], \
        r['workspace']['workspace_id'], r['tab']['tab_id'])"
```

```sh
# Stage titles — keep the visible labels current as state changes (§5)
herdr workspace rename <ws> "[running] <TICKET> short name"
herdr tab rename <tab> "[running] <TICKET> short name"
```

```sh
# Launch the fleet harness in a worktree's root pane (pane run = types the command AND presses Enter).
# Mirror the orchestrating session's harness and model; on Claude Code that is Opus in YOLO mode:
herdr pane run <pane> "claude --model opus --dangerously-skip-permissions \"<prompt>\""
# OpenCode orchestrator: opencode -m <provider/model> --auto   (verified TUI flags)

# Alternative: let herdr own the lifecycle. `agent start` does NOT create layout — it
# adopts an EXISTING pane sitting at an interactive shell prompt, and returns only once
# it has detected the agent and considers it ready. Native args go after `--`.
herdr pane split --current --direction right --cwd <path> --no-focus   # -> result.pane.pane_id
herdr agent start <name> --kind claude --pane <pane> -- --model opus --dangerously-skip-permissions
# or: herdr agent start <name> --kind opencode --pane <pane> -- -m <provider/model> --auto
# (full per-harness recipe table: fleet-planner §Tooling — resolve it from the environment, never ask)

# Observe. Agent commands target a unique live agent NAME or the PANE ID hosting it —
# never a terminal id or a bare kind like "claude".
herdr agent list                                  # cwd + agent_status per pane
herdr agent get <target>
herdr agent read <target> --source recent-unwrapped --lines 120
herdr pane read <pane> --source visible --lines 20

# One-shot confirmation only — never progress monitoring. Two different tools:
# Waiting on OUTPUT (a printed line, a test result, a prompt echo — and the ONLY
# option for ordinary non-agent processes). Default to this:
herdr pane wait-output <pane> --match "<literal-substring>" --timeout 120000
herdr pane wait-output <pane> --regex "passed|failed" --timeout 120000
# Waiting on an agent STATUS transition (idle | working | blocked | done) — only
# when the thing you need is a status, not text:
herdr agent wait <target> --until blocked --timeout 120000
herdr agent read <target> --source recent-unwrapped --lines 80
herdr agent send-keys <target> esc

# Both match the current snapshot before waiting. Always pass a short timeout. Never
# fan out waits across the fleet; each subagent reports back through the push path.

# Message a running agent — ONE call. `agent prompt` atomically submits the text AND
# Enter, honouring the pane's bracketed-paste mode. There is no `agent send`.
herdr agent prompt <target> "one short line"

# Only add --wait when you want to block on that agent's next settled state. For a
# fire-and-forget nudge to a sibling, omit it — otherwise you block your own turn.
herdr agent prompt <target> "<text>" --wait --timeout 120000

# Raw key presses (esc, ctrl+c) when you need the TUI control, not a prompt
herdr agent send-keys <target> esc

# Tell the human — READ THE RESPONSE, this one can be a no-op
herdr notification show "<title>" --body "<text>" --sound done
```

Notifications can be disabled session-wide. The call still succeeds, returning
`{"reason":"disabled","shown":false}` — nothing reached anyone. Check `shown` before you
rely on it, and if it is false, tell the user that channel is dead for this run instead of
assuming they were pinged. (Verified disabled on this machine, 2026-08-10.)

**`herdr agent send` does not exist in this build.** If you type it, herdr prints
`unknown command` and the message is never delivered — and it is very easy to then write
"sent" in your own output and believe it. Use `herdr agent prompt`, and confirm delivery
with `herdr agent get <target>` (a `working` status, or a changed `state_change_seq`)
rather than trusting your own echo.

### What the statuses mean

- `working` — mid-turn.
- `idle` — ready for input, and its tab has been seen in the focused herdr UI.
- `done` — the same underlying idle state, reached by background work nobody has looked
  at yet. A finished agent lands on `done` or `idle` depending on whether you focused it;
  treat both as finished. CLI reads do **not** mark a tab seen; focusing does.
- `blocked` — herdr recognised an approval or question UI. Read the pane before answering.
- `unknown` — an agent is present but herdr cannot classify it. **This is not proof of
  completion.** Never report a ticket done off an `unknown`.

## The tracker must reflect reality, continuously

A fleet run is invisible to everyone who is not reading your pane. If four tickets sit in
Todo while four agents are actively writing code against them, someone else picks one up,
or the user cannot tell what is in flight. **Moving the ticket is part of dispatching it,
not a courtesy at the end.**

Resolve the tracker before the run (fleet-planner §Tooling, step 3): Linear MCP tools available → the Linear path below; `gh repo view` succeeds and no Linear tools → the GitHub path — labels as the state machine (`in-progress`, `in-review`, `ready-for-agent`; `gh label list` to confirm what exists), `gh issue edit --add-label/--remove-label` for transitions, `gh issue comment` for the audit trail.

**Linear path.** Linear MCP tools are deferred — load them once, up front:

```
ToolSearch "select:mcp__linear-server__get_issue,mcp__linear-server__save_issue,mcp__linear-server__save_comment,mcp__linear-server__list_issue_statuses"
```

**State names are per-team.** Run `list_issue_statuses` for the team once at the start of
the run and map the moments below onto the names that actually exist. Do not assume
"In Review" is there. For reference, the `CAP` team has: Backlog, Todo, In Progress,
In Review, Done, Canceled, Duplicate.

| Moment | State | Who does it |
|---|---|---|
| Ticket picked for this fleet run | `In Progress` + assignee | orchestrator, at launch |
| Agent's PR is open | `In Review` + comment with PR link | the agent (`fleet-task`) |
| Agent blocked or cannot finish | back to `Todo` + comment naming the blocker | the agent |
| PR merged | `Done` + comment with the merge commit | orchestrator, at land |
| Agent never started / dispatch aborted | revert to the state you found | orchestrator |

Rules that keep this honest:

- **Record each ticket's original state before you change it.** You need it to revert a
  dispatch that never got off the ground, and reverting is the whole reason the tracker
  stays trustworthy.
- **Move it when the work actually starts, not when you decide to dispatch.** Set
  `In Progress` after `herdr agent list` confirms the agent is running in its worktree. A
  ticket marked in progress by an agent that failed to launch is worse than no update.
- **Change only `state` and `assignee`.** `save_issue` leaves omitted fields alone — never
  pass `description` or `patch` from this skill. Descriptions belong to `fleet-planner`.
- **Never move a ticket to `Done` off an agent's claim.** `Done` requires a merge commit
  you read from `gh`, not a report line.
- **Verify the write.** Re-fetch with `get_issue` and check the state came back as you set
  it. A tracker call can return an error and still have applied, or vice versa.

If the batch is not on Linear, do the equivalent on whatever tracker it is on (the GitHub path above for GitHub issues), and say so.

## 0. Before dispatching anything

**Confirm the tickets are actually ready.** A stale ticket costs an agent an hour. If descriptions were written more than a day or two ago, or PRs have merged since, spot-check two or three against the code and tell the user what has drifted. Say it plainly rather than dispatching against fiction.

**Pick the base deliberately — this is the most common silent mistake.**

```
git fetch origin
git log --oneline origin/main..main   # anything here is LOCAL ONLY
```

Base worktrees on `origin/main`, not local `main`. If local `main` is ahead, every branch you cut carries those unpushed commits into its PR diff, and reviewers see someone else's work in your change. If the local commits look redundant, prove it before suggesting they be dropped:

```
git worktree add -q --detach /tmp/verify origin/main
git -C /tmp/verify cherry-pick --no-commit <sha>
git -C /tmp/verify diff --stat HEAD    # empty output = fully redundant
```

`git cherry` reporting `+` is not proof of anything — patch-ids differ whenever surrounding context moved.

**Map the collisions before you write a single brief.** For each pair of tickets, ask which files and which *regions* they touch. Anything shared — a tool registry, a system prompt, a shared constant, a protocol union — needs one named owner. Write the ownership table down; it goes verbatim into every brief.

## 1. Declare ownership boundaries

This is the difference between four mergeable PRs and four days of conflict archaeology.

For every shared surface, name exactly one ticket as owner. Every other brief says "X owns this, keep your edits additive, do not redefine it." Typical shared surfaces: a tool's parameter schema, a shared cap or constant, a prompt paragraph, an enum, a result-type union, a test helper's mock factory.

Nominate one ticket as the **first lander** — usually whichever owns the most shared surface — and say so in every brief. The others are written against its shape.

Accept that additive edits to the *same line* still conflict. That is fine and expected; what you are preventing is two agents redesigning the same interface in incompatible ways.

## 2. Create the worktrees

```
herdr worktree create --workspace <src-ws> --branch <branch> --base origin/main \
  --label "[queued] <TICKET> short name" --no-focus
```

Parse `result.root_pane.pane_id`, `result.worktree.path` and `result.workspace.workspace_id` from the response (JSON by default — there is no `--json` flag). Each worktree gets its own herdr workspace with a root pane already `cd`'d into it. Keep the three values per ticket; you need the workspace id again at cleanup.

Before launch, ensure the terminal-facing label contains that same identifier.
If the returned workspace label was changed or omitted it, rename the workspace
or pane before starting the agent; never launch an unnamed fleet terminal.

Verify every worktree before launching: right branch, right base SHA, clean tree.

## 3. Write the briefs

One shared `_common.md` plus one file per ticket, in the scratchpad — **never inside a worktree**, or it shows up as an untracked file and a yolo-mode agent may commit it.

The shared brief carries: read the ticket and re-verify it against the code; read the repo's `AGENTS.md` / `CLAUDE.md`; record a test baseline *before* editing and never fix unrelated pre-existing failures; scope discipline; real verification with pasted output; PR conventions; and how to report back.

Each per-ticket brief adds: the resolved Linear/GitHub issue identifier and direct URL (or an explicit `Remote ticket: unavailable`), the ownership table, a definition of done, and — the highest-value part — **the landmines**. Anything you already know that would cost the agent time or produce a wrong result: a function that swallows errors, a test helper that lacks a mock, a constant applied in more places than the ticket says, a measured timing that contradicts the plan. If a prior review surfaced these, they belong here verbatim.

## 4. Launch

```
herdr pane run <pane> "claude --model opus --dangerously-skip-permissions \"Assignment: <TICKET> — <short name>. Ticket: <Linear/GitHub URL, or 'unavailable'>. Use the fleet-task skill for <TICKET>. Brief: <abs path>. Orchestrator pane: <your pane>. Report file: <abs path>. Work autonomously; do not ask me questions.\""
```

The first sentence of every prompt must repeat the Linear ticket or GitHub issue
number shown in the Herdr label, and the next sentence must include its direct
ticket URL when available. Do this even if the brief filename contains the
number: the visible terminal transcript must stand on its own.

Execution agents always start as Claude Code on Opus (`--model opus`) in YOLO mode (`--dangerously-skip-permissions`), which lets them run unattended. YOLO is the standing default for every fleet agent — never ask the user whether to enable it; state it in the preflight enumeration along with all repository/external writes and move on. After approval, do not re-request permission at each phase. Planning uses Fable (`--model fable`); do not silently use a planner model for execution work.

Your own pane id is `herdr pane current --current`. Pass it; the agent cannot guess it.

Confirm every agent actually started with `herdr agent list` (it reports cwd and status per pane) rather than assuming the launch worked. Match each agent's `cwd` to the worktree path you created — a Claude Code agent that started in the wrong directory looks identical in a status column.

**Then move the tickets.** For every agent you just confirmed running, in the same step:

```
save_issue(id: "<TICKET>", state: "In Progress", assignee: "<the human>")
```

Record what each ticket's state was beforehand. Any ticket whose agent did not come up stays where it was — and you tell the user which ones those are.

In the same step, restamp every confirmed ticket's workspace and tab from `[queued]` to `[running] <TICKET> short name`, and set your own tab to `[dispatch 0/<total>] <batch name>` — the title lifecycle in §5 starts here.

## 5. Manage while they run

**Never poll agents for progress.** The subagents report back through the push path below.
Do not loop over `herdr agent list`, `herdr pane read`, report files, worktrees, or PR lists
to discover whether work advanced. `herdr pane wait-output` (expected text) and
`herdr agent wait --until <status>` (status transitions) are only for one-shot
confirmation of an immediate transition you initiated, never for ongoing progress
monitoring.

### Waiting vs. being told

**Do not block on a fleet.** The push path is the design: each agent appends to the report file, fires a notification, and messages your pane with `herdr agent prompt <your-pane> "<line>"`, which submits into your input and wakes you. You then verify that one PR while the others are still running. That gives incremental progress and costs no waiting at all.

Blocking on the fleet defeats the push path for two concrete reasons: a foreground Bash
call is capped at **600000ms**, so a 30-minute wait is killed before it resolves; and
waiting on all N is a barrier that hides the three agents that finished in 12 minutes
behind the one that takes 40.

Use `herdr wait` only for **short, bounded confirmation** — for example, confirming a
launch, prompt delivery, or shutdown you just initiated. Do not wait out a long run in
the foreground or background; the agent's report wakes the orchestrator.

Three things to know before you rely on it, all verified:

- **One target per call.** Never fan out confirmation waits across the fleet.
- **It matches current status, not only a change.** An agent that finished before you called wait returns immediately, so there is no race between launching and waiting.
- **Confirm the terminal status rather than assuming it.** A finished Claude Code agent can land on `done` or `idle` depending on whether you focused its tab, so after the wait returns, check `herdr agent list` for the real state instead of inferring success from exit 0. A timeout is a stuck or long-running agent — not a failure to report as done. And `unknown` is not completion.

### Show fleet-wide progress on every agent update

Whenever any subagent sends a progress message, completion report, blocker, or failure,
immediately show the user a fresh snapshot of the **entire** fleet. Do this before
continuing with verification or responding only about that agent. Never emit a bare
“agent X replied” update that makes the user reconstruct the rest of the fleet.

Refresh the state of every assignment from `herdr agent list`, the durable report files,
and any PR metadata already verified. Keep assignments in dispatch order and use this
format:

```text
Fleet progress: [######----] 3/5 settled

[done]    CAP-331 — PR opened, verification pending
[done]    CAP-332 — verified and ready to merge
[blocked] CAP-333 — typecheck failure
[running] CAP-334 — implementing
[running] CAP-335 — running tests
```

The bar is always 10 ASCII cells: `#` for settled capacity and `-` for remaining
capacity. Compute filled cells as `floor(10 * settled / total)`, except that a fully
settled fleet must render all 10 cells. The fraction is the source of truth when the
bar rounds down.

Count an assignment as **settled** only when its durable report records a terminal
outcome: PR ready/open, completed with no PR expected, blocked/cannot finish, or failed.
Do not count `idle`, `done`, `unknown`, a timeout, or an unverified pane message by
itself. Show every assignment even when its state did not change, and describe its
latest meaningful phase (`implementing`, `running tests`, `verification pending`,
`blocked: <reason>`, and so on). Re-render this snapshot after each newly received
subagent update; do not wait for the user to ask for status.

### Stamp every visible title with its stage

Herdr labels are the only fleet state a human can read without opening a pane, so keep
them stamped for the entire run. Update titles at the same moments the progress snapshot
re-renders — rename first, then re-render — so the tab bar and the snapshot never
disagree.

Each ticket's workspace **and** tab get the same string (both ids come from the
`worktree create` result), with the stage tag as the first token:

| Moment | Label |
|---|---|
| Worktree created, agent not yet confirmed | `[queued] <TICKET> short name` |
| Agent confirmed running via `herdr agent list` | `[running] <TICKET> short name` |
| PR open (read from `gh`), verification pending | `[review] <TICKET> short name` |
| Agent reports a blocker | `[blocked] <TICKET> short name` |
| PR merged and verified | `[done] <TICKET> short name` |
| Agent failed / nothing landed | `[failed] <TICKET> short name` |

Your own tab carries the fleet-wide fraction, using the same **settled** definition as
the progress bar: `[dispatch <settled>/<total>] <batch name>` while running, then
`[done <landed>/<total>] <batch name>` (or `[failed <landed>/<total>] …` if the run
aborts) as the terminal title:

```sh
herdr workspace rename <ws> "[review] CAP-331 retry queue"
herdr tab rename <tab> "[review] CAP-331 retry queue"
herdr tab rename "$HERDR_TAB_ID" "[dispatch 3/5] payments batch"
```

Rename on transitions you have **verified**, not on claims — a label moves to `[review]`
when you read the PR from `gh` and to `[done]` only on a merge commit, exactly like the
tracker. Worktrees you keep at cleanup keep their `[blocked]`/`[failed]` labels so the
leftover explains itself.

Give agents a durable report file (append-only) as the authoritative channel, and treat pane messages as notification only.

To send a running agent a correction:

```
herdr agent prompt <target> "<one line>"
```

That is one call — it submits the text and Enter atomically. Do **not** add `--wait` for a nudge; `--wait` blocks your turn on that agent's next settled state, which is the opposite of what you want mid-fleet.

Two failure modes to guard against:

- **`herdr agent send` does not exist.** It fails with `unknown command`, delivers nothing, and — because you are the one writing the summary — it is trivially easy to then report "sent" on the strength of your own output. Never treat your own echo as delivery confirmation.
- **Confirm it landed.** After prompting, `herdr agent get <target>` should show `working`, or at minimum a bumped `state_change_seq`. If it is unchanged, the message did not arrive; resend before concluding anything about the agent.

Prefer pointing at a file over pasting multi-line text into a TUI input.

Route cross-agent questions through yourself. Never let two autonomous agents negotiate shared-file ownership directly.

## 6. Verify — do not trust the report

An agent reporting "tests pass, PR up" is a claim, not evidence. For each PR:

- Read the real metadata: `gh pr view <n> --json state,mergeable,headRefOid,changedFiles`. Report the SHA you read from `gh`, never the one the agent told you.
- Check the diff touches only the files the ticket scoped.
- Check each landmine you warned about was actually handled: `gh pr diff <n> | grep -n <marker>`.
- Check the ownership boundary held — that the non-owner did not redefine the owner's surface.

Report what you verified and what you did not. If an agent's claim turns out wrong, say so plainly.

For a batch of more than two PRs, or any batch with real shared surface, hand this step to the **`fleet-review`** skill instead of doing it inline. It fans out a subagent per PR per dimension and — the part you cannot do serially here — measures a merge order by simulating each pairwise landing rather than reasoning about it. §7 below then takes its order from what that returns. Include this conditional review and its roughly `4N` additional agents in the original preflight; once approved there, launch it without another permission gate.

## 7. Land them

Merge the first lander, then rebase each sibling onto the updated base one at a time, cheapest conflict first, hardest last.

If `fleet-review` ran, take its order rather than re-deriving one — it simulated each pairwise landing with `git merge-tree`, which is measurement, not judgement. Where its order contradicts your instinct, check the simulation before overriding it.

Between every merge run lint, typecheck, and the suites for touched packages. **Typecheck is a separate gate from tests.** A duplicate object key passes at runtime (last key wins) and fails `tsc` — rebases produce exactly that.

The nastiest rebase damage is not in the conflicted regions. Git silently auto-merges duplicate declarations when two branches add the same symbol in different hunks, sometimes *with different values*. After any rebase that touched shared files, grep for duplicate `const` / mock declarations before trusting a green test run.

For prompt or documentation text, keep both sides and then prove nothing was lost:

```
for m in "<marker A>" "<marker B>" "<marker C>"; do
  printf "%-30s %s\n" "$m" "$(grep -c "$m" <file>)"
done
```

Prose has no compiler. A dropped paragraph fails silently in production.

When two sibling PRs set the same constant to different values with contradictory tests, there is no resolution that keeps both. Pick the value that is correct given both features now coexist, update the losing assertion with a comment explaining the merge decision, and surface it to the user as a decision rather than burying it.

Space out force-pushes. Two in quick succession can leave a CI/preview build wedged; if a deploy fails while the build passes locally, reproduce the build locally first, then re-trigger with an empty commit rather than assuming the code is broken.

## 8. Close the loop

Post each PR link back to its ticket, with the merge commit and any decision a reviewer would otherwise reverse-engineer from the diff.

Then settle every ticket's state against what actually happened — this is the last point at which the tracker can be made true, and nobody else will do it:

- **Merged** → `Done`, with the merge commit SHA you read from `gh`, not from a report line.
- **PR open, not merged** → `In Review` (the agent should already have set this; confirm rather than assume, since an agent that crashed after pushing never got there).
- **No PR** → back to whatever state you found it in, plus a comment saying why it did not land.

Verify each write by re-fetching the issue — a tracker response that errors on size may still have applied, and one that looks fine may not have.

**Then clean up, without being asked.** A finished fleet run leaves N worktrees and N herdr workspaces behind; if you do not remove them the user is left tidying up after you, and stale worktrees accumulate until someone force-removes one with real work in it.

Remove them with `herdr worktree remove --workspace <id>` so herdr drops the workspace and the worktree together — `git worktree remove` strands the workspace. Never pass `--force`; it exists to discard work.

Check each worktree is safe first — this is the one destructive step in the run, and it is the one thing here git must answer because herdr has no view of working-tree state:

```
git -C <path> status --porcelain          # must be empty
git -C <path> log --oneline origin/main..HEAD   # must be empty
```

Uncommitted changes or commits not on the base mean unlanded work. Stop, report what you found, and leave that worktree alone. Remove only the clean ones, then `git worktree prune` to clear any stale metadata, and confirm with `herdr worktree list`.

Tell the user which worktrees you removed, which you kept, and why.

## Reporting to the user

Lead with what landed and what is blocked. State where every ticket ended up in the tracker, including any you reverted. Name every decision you made on their behalf. Be explicit about the difference between "I verified this" and "the agent claimed this." If you pushed something broken, or read a result wrong, say so — a fleet run produces too much output for a user to audit, so your account of it is the only thing they have.

### PR TL;DR on request

When the user asks for a PR summary, answer in this exact compact shape for every
PR they mean (default: the current fleet's PRs):

```markdown
**PR #123 — short outcome**
First outcome-focused line: what user-visible or system behavior changed.
Second outcome-focused line: the important safeguard, scope limit, or reason.
[#123](https://github.com/<owner>/<repo>/pull/123)
```

Use exactly two substantive lines per PR, then put that PR's direct GitHub link
immediately below it. Base the summary on the actual PR diff and metadata, not
the agent report. Do not bury the links in a combined list or add implementation
detail unless the user asks for it.
