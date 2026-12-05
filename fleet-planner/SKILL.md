---
name: fleet-planner
description: |
  Turn a batch of tracker tickets (Linear or GitHub issues) into implementation-ready PRDs by running planning agents in parallel — the Claude Code Workflow tool on Claude Code, Herdr panes hosting the orchestrator's own harness everywhere else — re-verifying them against the codebase, drafting via the to-spec template, adversarially checking every claim, publishing back to the tracker, and keeping each ticket's status current as it is planned. Use when the user hands over several tickets to plan, wants a parent issue's subtasks fleshed out, or asks to "write PRDs for these".
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
---

# Fleet planner

Plans N tickets in parallel and publishes each back to its Linear issue. The output feeds `fleet-dispatch`, which implements them; keep the fleet suite in sync.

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

## Autonomous run contract

Treat the approved preflight as authorization to carry the named planning batch through
discovery, agent orchestration, verification, Linear publication, tracker transitions,
handoffs, and cleanup. Do not ask for permission between phases, per ticket, or after
routine status updates, and do not turn progress reports into “continue?” gates.

Before launching, make one concise preflight request that enumerates the tickets, agent
count, runtime, unattended mode, and planned Linear writes. Obtain any explicit approval
required by repository or safety rules in that single request. Once granted, continue
autonomously until the batch reaches a terminal outcome. Ask again only when an action
falls outside that approved batch, is destructive or irreversible, needs a credential,
requires a material product decision, or is otherwise subject to a new explicit-approval
rule. Batch related approval needs together instead of interrupting once per step.

Do not poll subagents for progress. Every planning launch contract requires the child to
push `HANDOFF_READY` or `BLOCKED` to the explicit parent pane, so after submitting the
wave, yield or do other useful orchestration work until a child reports back. Do not
repeatedly read panes, agent status, artifact paths, or the run report to discover whether
work advanced. On a pushed message, read the named durable artifact and perform one-shot
verification. Use a bounded wait only to confirm an immediate transition you just caused,
such as launch, prompt delivery, acknowledgement, or pane closure; never use waits as
progress monitoring.

Never hand-roll a wait loop either: no `for`/`while` + `sleep` shell loop that polls for
`*.result.json`, `*.draft.json`, pane text, or child status, no matter how bounded. A
shell loop holds your turn until it finishes, so every `HANDOFF_READY` a child pushes
during it queues behind the loop and is delivered late — the loop delays the very handoff
it is waiting for. When you have nothing useful to do, end your turn and let the child's
message wake you.

## Substrate: Instabox cloud

When the run's substrate is Instabox (see `fleet-deploy/instabox.md` §Choosing it), the audit,
draft and verify agents are cloud Workers, not herdr panes or local `Workflow` agents: launch
each with `spawn_worker(runner: "cloud", base: "main", read-only)` and a
self-contained brief (ticket text, the pinned `origin/main` SHA, the output schema). A Worker
has no shared checkout, so it returns its result by pushing one artifact file to a scratch
branch `fleet-plan/<run>/<ticket>-<role>` (the one exception to "never create branches" — that
branch holds only the artifact and is deleted at the end) and reporting the path with
`report_to_workspace`. You read the artifact by ref (`git show origin/<branch>:<path>`), never
by trusting the report text. Publishing to the tracker stays yours. Same cap and cleanup
rules as `fleet-deploy/instabox.md`.

## Tooling

Resolve three things the moment this skill is invoked, from the environment — never by asking the user, and never by probing mid-run:

1. **Transport.** Claude Code with the `Workflow` tool → the Workflow branch in §3. Any other host → the Herdr branch in §3; if `HERDR_ENV` is not `1`, stop and tell the user the planning fleet must be started from a Herdr-managed pane.
2. **Agent recipe.** Read the target repo's `.fleet` first: if it pins `planner.*` (or `default.*`), that recipe is what launches — `../docs/SPEC_fleet-project-config.md` defines the format, the resolution order, and the no-silent-fallback rule. Only when neither `.fleet` nor an instruction in the invocation names one does the fleet mirror the orchestrating session: same harness, same model. Use this table instead of discovering flags by trial and error:

   | Orchestrator | Herdr launch | Model flag | Unattended flag |
   |---|---|---|---|
   | Claude Code | `--kind claude` | `--model fable` (`model: 'fable'` in Workflow) | `--dangerously-skip-permissions` |
   | OpenCode | `--kind opencode` | `-m <provider/model>` (the session's own model, e.g. `kimi-for-coding/k3`) | ensure permissions cannot block: `--auto` where the installed version accepts it, or `permission: {"*":"allow"}` in `opencode.json` before launch |
   | anything else | `--kind <kind>` from `herdr agent`'s kind list | that CLI's model flag | that CLI's auto-approve flag |

   On Claude Code, Fable is the planning model and Opus is reserved for the execution fleet — by default, unless `.fleet` pins a different `planner.model`; elsewhere the fleet uses whatever model the orchestrator is running, again unless `.fleet` says otherwise. One `<cli> --help` is allowed to confirm a flag for a kind not in the table; re-probing a kind the table already covers is wasted time.

3. **Tracker.** Linear MCP tools available → the Linear path below. Otherwise `gh repo view` succeeding → the GitHub path below. The tracker decides how tickets are fetched, how state is displayed, and where PRDs publish — resolve it before scoping, so no agent has to discover it mid-run.

### Herdr-only invariant

On every non-Claude host, **use Herdr for all subagents, without exception**. Herdr must create, start, prompt, follow up with, wait for, inspect, replace, and close every audit, draft, verifier, retry, recovery, or one-off helper agent used by this skill. Never use `Workflow`, `Task`, a native `spawn_agent`/subagent API, a background-agent tool, or a directly launched agent process for any part of the planning fleet. If Herdr cannot launch or control a required agent, stop and report that blocker instead of bypassing Herdr.

Both branches preserve the same `2N + 1` topology and prompts: one shared audit, then one draft and one independent verifier per ticket.

Planning agents share the current checkout read-only, and plan against the latest `origin/main` read by ref rather than against whatever the working tree happens to hold (see “`main` is never yours to modify”). Never create branches, commits, or PRs from this skill. The one worktree this skill may create is the throwaway detached read-only tree described there, in the scratch directory, removed when done — never a branch worktree, and never one inside the repo. The Herdr branch uses only the parent's current tab: keep the parent on the left and stack named subagent panes with equal height on the right. Never create another tab, workspace, or worktree.

Read-only `git` and `gh` are how you establish what has actually shipped (`git log origin/main`, `gh pr list --state merged`) — Herdr has no view of version control. Planning writes to the issue tracker only.

**Fetch once, at the top of the run, and record the SHA.** `git fetch origin` then `git rev-parse origin/main`. Pass that SHA into every subagent prompt as the ground truth they must read against, and put it in the preflight. Every agent in a planning run must be looking at the same `main`; a fleet where the audit read one commit and the verifiers read another produces disagreements that are artifacts of timing, not of the code.

Invoking this skill is the user's opt-in to multi-agent orchestration. Follow the
Autonomous run contract above: present the tickets, agent count, runtime, unattended mode,
and tracker mutations in one preflight, obtain the required approval once, then run the
approved batch without phase-by-phase permission prompts. Fleet agents always run
unattended with the resolved recipe's auto-approve flag; that is the standing default for
every fleet agent — name it in the preflight, as `fleet-dispatch` does, but never ask the
user whether to enable it.

A preflight fits in one message:

```text
Batch: <tickets, or "creating 1 issue from your description">
Agents: 2N+1 = <k> (<harness>/<model>, unattended, Herdr panes in this tab | Workflow)
Agent recipe: planner = <kind> / <model> <flags>   (from .fleet | .fleet.local | built-in default)
Tracker writes: create issue(s) if needed; In Progress at draft start and held there; body=PRD at publish; ready-for-agent label on GitHub at done; revert on failure
No branches, commits, or PRs, and nothing written in the checkout — planning is read-only, grounded on `origin/main` at <sha>.
```

## Keep the tracker in step with the planning run

Planning is work, and while it is happening the ticket should say so. Otherwise a batch is planned, then dispatched, and the tracker only learns about any of it at the end.

**Linear path.** Load the Linear tools once, up front — they are deferred:

```
ToolSearch "select:mcp__linear-server__get_issue,mcp__linear-server__save_issue,mcp__linear-server__save_comment,mcp__linear-server__list_issue_statuses"
```

**State names are per-team.** Call `list_issue_statuses` for the team once before the agents launch, and pass the resolved names into every agent — a subagent that guesses "In Review" on a team that calls it something else silently no-ops or errors mid-run. The `CAP` team has: Backlog, Todo, In Progress, In Review, Done, Canceled, Duplicate.

**GitHub path.** No Linear MCP tools and `gh repo view` succeeds → the tracker is GitHub issues, which has no workflow states: labels are the state machine, comments the audit trail. Read the repo's labels once (`gh label list`) and map by name — the fleet convention is `in-progress` (agent actively working) and `ready-for-agent` (planned, ready for pickup). Fetch with `gh issue view <n> --json body,labels,title`, publish with `gh issue edit <n> --body-file <prd.md>`, transition with `gh issue edit <n> --add-label/--remove-label`, note failures with `gh issue comment <n>`. Touch only the body and these two labels — never assignee, milestone, or other labels.

| Moment | State |
|---|---|
| Its draft agent starts | `In Progress` (Linear) / add `in-progress` label (GitHub) |
| PRD published and verified | **stays `In Progress`** (Linear) / swap `in-progress` → `ready-for-agent` (GitHub) — planned, ready for `fleet-dispatch` |
| Publish failed | leave the state alone, comment what failed |
| Ticket turns out already shipped | leave the state alone, flag it to the user |

**A planned ticket does not go back to `Todo`.** Planning is work, and a ticket someone
has just written a verified PRD for is not waiting to be started — it is underway. On
Linear it goes to `In Progress` when its draft agent starts and **stays there** through
publication and on into the `fleet-dispatch` run, which moves it to `In Review` when its
PR is up. Bouncing it back to `Todo` at publish makes the board claim nobody is working on
something two agents just spent an hour on.

GitHub issues have no workflow states, so the labels carry it instead: `in-progress` while
drafting, swapped to `ready-for-agent` at publish so `fleet-dispatch` can find it.

`In Progress` → `Todo` reads as a step backwards, and it is meant to: the ticket is briefly being worked on by a planner, then returns to a resting state that now means *ready to implement* rather than *ready to plan*. If the team's convention differs, follow the discoverable convention. Ask only when it cannot be resolved and the choice would materially alter the workflow.

Record each ticket's original state before the run so a failed publish can be reverted. Change only `state` — the description is written by the publish stage and nothing else here should touch it. Verify each transition by re-fetching; do not infer success from a call that did not visibly error.

Never move a ticket to `Done` from this skill. Planning does not complete anything.

## 1. Scope the batch

Resolve the ticket list first — either the IDs the user named, or the subtasks of a parent (`list_issues` with `parentId` on Linear; GitHub has no subtasks, so plan exactly what the user named). **If the user described work but named no tickets, do not stop to ask which tickets to plan** — create the ticket(s) from their description on the resolved tracker (`gh issue create` / Linear `save_issue`) and list the creation in the preflight. Ask only when the target repo or tracker itself is ambiguous. Read each ticket. Then establish the three things the planning pipeline depends on:

**How stale are they?** Check what has merged since each description was written (`git log`, `gh pr list --state merged`). If work has landed, the plans must describe what *remains*, not re-plan shipped code. Tell the user what you found before spending tokens on it.

**Where do they collide?** Tickets in one batch usually touch the same files. Identify the shared surfaces — a tool's parameter schema, a shared constant, a prompt paragraph, an enum, a protocol union — and decide which ticket owns each. The plans must agree, or you get N documents each claiming the same interface. Nominate a first lander.

**Is the thing even expressible?** Distinct from staleness, and the failure that produces the most confident nonsense: a ticket can assume a capability the platform does not have. Before planning, check what the underlying layer actually supports — does that venue's SDK expose that order type, does that API have that endpoint, does that schema carry that field? Two tickets that sound like the same feature on two platforms are often completely different designs, and a plan built on a primitive that does not exist is fiction that reads as competent. Make this an explicit question in the audit prompt and tell the verifier to reject any claim of support it cannot find in the code.

All three findings go into the planning run as shared context.

## 2. Decide what happens to existing detail

If the descriptions already contain code-verified plans, the PRD template's (Appendix A) "no file paths" rule will destroy real value. The resolution: PRD body follows the template (prose, deep modules, user stories), then an appended `## Implementation Notes (code-verified <date>)` section carries the file-and-symbol detail forward, **corrected** — shipped steps struck, invalidated steps marked superseded.

This is a judgment call. State it to the user rather than silently choosing.

## 3. Run the planning pipeline

Shape: one shared ground-truth audit, then a pipeline of draft → verify-and-publish per ticket. The audit exists so N agents don't each re-read the same subsystem and reach N contradictory conclusions.

Roughly `2N + 1` agents. Say so before launching.

### Stamp the tab title with the stage

When the session lives in a Herdr pane (`HERDR_ENV` = 1) — on either branch, since
`herdr tab rename` is just a shell command — keep your own tab's title
(`$HERDR_TAB_ID`) stamped with the current stage and the fraction of tickets that
have cleared it:

```sh
herdr tab rename "$HERDR_TAB_ID" "[planning] <batch> PRDs"       # audit underway
herdr tab rename "$HERDR_TAB_ID" "[drafting 2/5] <batch> PRDs"   # 2 of 5 drafts validated
herdr tab rename "$HERDR_TAB_ID" "[review 3/5] <batch> PRDs"     # verify & publish wave
herdr tab rename "$HERDR_TAB_ID" "[done 5/5] <batch> PRDs"       # terminal — or [failed <k>/<N>] if the run aborts
```

On the Workflow branch you cannot rename mid-workflow: set `[planning 0/<N>]` before
invoking `Workflow`, and stamp the terminal tag from the parsed results as soon as it
returns. On the Herdr branch, rename at every wave boundary and bump the fraction each
time you validate a child's handoff. The fraction in the title must match what you
report to the user — never let them disagree. Outside Herdr, skip this; never guess a
tab id.

### Claude Code: use Workflow

### Bound the audit before you launch it

The audit is one agent reading for everybody else, which makes it the one place where an
open-ended prompt is expensive rather than merely slow. An agent told to "read the files
every ticket touches" will read all of them end to end, and a planning agent that spends
its whole context reading returns nothing at all — the run dies on a stall watchdog after
burning the tokens, and no draft agent ever starts.

So the audit prompt you write must carry a budget, always:

- **Name the files.** An explicit list of at most six paths, chosen in step 1, not a
  description of a category of file for the agent to resolve.
- **Cap whole-file reads.** Over roughly 500 lines, `git grep -n` for the symbol and read
  only that range. Changelogs, generated files, and lockfiles are grepped, never read.
- **Give it an exit.** Say what to do when the budget runs out: return the partial artifact
  with an `openQuestions` entry. A partial audit the draft wave can start from beats a
  complete one that never arrives.
- **Do not re-derive what you already know.** Anything step 1 established goes into
  `CONTEXT` as a finding. Paying an agent to rediscover it is the same waste twice.

If a subsystem genuinely cannot be characterised inside that budget, that is a signal to
split the audit across two agents by area — never to lift the budget.

The prompts below are written for the Linear path. On the GitHub path, swap the tracker steps for the equivalents from the tracker section: step 0 becomes `gh issue view` + record labels + `--add-label in-progress`; step 4 becomes `gh issue edit --body-file`; step 6 becomes the `in-progress` → `ready-for-agent` label swap. `TEMPLATE` is the PRD template in Appendix A; `AUDIT_SCHEMA`/`DRAFT_SCHEMA`/`PUBLISH_SCHEMA` are in Appendix B — pass them verbatim, do not re-derive them.

```js
export const meta = {
  name: 'plan-tickets',
  description: 'Re-verify each ticket against the code and publish a PRD to Linear',
  phases: [
    { title: 'Ground truth', detail: 'one shared audit of the affected subsystem' },
    { title: 'Draft PRD', detail: 'per-ticket verification and authoring' },
    { title: 'Verify & publish', detail: 'adversarial check, then save to Linear' },
  ],
}

const TICKETS = args.tickets          // [{ id, scope }]
const CONTEXT = args.context          // staleness + ownership findings from step 1
const TEMPLATE = args.template        // the to-spec template body
const STATES = args.states            // resolved team state names, e.g. { drafting: 'In Progress', planned: 'Todo' }
const BASE = args.baseSha             // `git rev-parse origin/main`, read ONCE before the run

phase('Ground truth')
const audit = await agent(
  `Audit <subsystem> and return shared ground truth for ${TICKETS.length} planning agents.
   Read <an explicit list of at most 6 files that every ticket touches> at ${BASE} — read by
   ref (`git show ${BASE}:<path>`, `git grep -n <pat> ${BASE}`), never by checking anything
   out and never from the working tree, which may be on another branch or dirty.
   For any file over ~500 lines, `git grep -n` for the symbols you need and read only those
   ranges — never the whole file. If you cannot answer within that budget, return what you
   have plus an `openQuestions` entry; do not keep reading.
   Report what EXISTS today, with the file you
   read it from. No speculation, no proposals. ${CONTEXT}`,
  { label: 'audit', phase: 'Ground truth', model: 'fable', schema: AUDIT_SCHEMA },
)
const auditText = JSON.stringify(audit, null, 2)

phase('Draft PRD')
const results = await pipeline(
  TICKETS,
  (t) => agent(
    `Write a PRD replacing the Linear description of ${t.id} (${t.scope}).
     0. ToolSearch "select:mcp__linear-server__get_issue,mcp__linear-server__save_issue".
        Fetch ${t.id}, RECORD its current state, then save_issue state:"${STATES.drafting}"
        so the tracker shows planning is underway. Return the recorded original state.
     1. Its description is a valuable but POSSIBLY STALE input, not truth.
     2. Verify every load-bearing claim against the code at ${BASE} (latest origin/main),
        read by ref only. Never checkout, commit, or write anything in the checkout.
        Cite ${BASE} for every code claim you make.
        Shared ground truth: <audit>${auditText}</audit>  ${CONTEXT}
        A claim you did not verify must not appear as fact.
     3. Write the PRD following this template exactly: ${TEMPLATE}
        No interview — you cannot ask questions; unresolved items go in Further Notes.
     4. Append "## Implementation Notes (code-verified <date>)" carrying the old plan
        forward, corrected: strike what shipped, mark what a merge invalidated.
     5. If already shipped, open with a bold status line and describe delivered
        behaviour in the present tense.
     Return the COMPLETE description markdown; a verifier publishes it.`,
    { label: `draft:${t.id}`, phase: 'Draft PRD', model: 'fable', schema: DRAFT_SCHEMA },
  ),
  (draft, t) => agent(
    `Adversarially review and then publish ${t.id}.
     <draft>${JSON.stringify(draft)}</draft>
     1. Try to REFUTE each load-bearing claim against the code. Default to refuted when
        you cannot confirm. Hunt in BOTH directions: work described as remaining that
        already shipped, and work described as shipped that has not.
     2. Check cross-ticket ownership matches the agreed table, and that no step violates
        repo rules.
     3. Fix every refuted claim, keeping the template structure and the appendix.
     4. Publish: re-fetch, then save_issue with the full markdown. Change ONLY the
        description (and the title if the draft flagged it inaccurate). Do NOT touch
        assignee, labels, priority, or parent.
     5. Re-fetch to confirm the write landed; report published:false if it did not.
     6. Only if step 5 confirmed the description landed, hold the ticket at
        "${STATES.drafting}" (In Progress) — do NOT move it back to Todo; planning is work
        and fleet-dispatch takes it from here. On GitHub, swap the label to ready-for-agent
        — planned and ready to implement. If publishing failed, restore the original state
        recorded in the draft stage instead. If the ticket turns out ALREADY SHIPPED, leave
        the state untouched and flag it; a human decides whether that is Done.
     7. Re-fetch once more and report the state you actually read back, not the one you set.`,
    { label: `verify+publish:${t.id}`, phase: 'Verify & publish', model: 'fable', schema: PUBLISH_SCHEMA },
  ),
)
return { perTicket: results.filter(Boolean) }
```

Every `model: 'fable'` in the workflow above is the built-in default. If Tooling step 2 resolved a `.fleet` `planner.model`, substitute that value in all three `agent()` calls — the option takes the same string you would pass that harness's model flag.

Give each stage a schema so results come back structured. Have the draft stage return `loadBearingClaims` explicitly — that is the attack surface the verifier works from, and naming it is what makes the second stage more than a rubber stamp.

### Every other host: use Herdr

The Herdr-only invariant is binding for this entire branch. Use Herdr as the transport for the exact audit, draft, and verify/publish prompts above. Before the first control command, follow Herdr's installed skill rather than trusting copied syntax:

```sh
test "${HERDR_ENV:-}" = 1
herdr --version
herdr --skill
herdr agent
herdr pane current --current
```

Never run bare `herdr`; it opens the TUI. Herdr responses are already JSON, so do not add a `--json` flag. Parse every pane ID and status from the response instead of predicting them. Responses wrap their payload in `result` — e.g. `herdr pane current --current` returns `{"result": {"pane": {"pane_id": ...}}}` — so extract with `jq '.result.pane.pane_id'` or equivalent; never hand-parse or split strings.

Create one run directory for prompts and structured results — the host session's scratch convention when one is configured (e.g. `./.omo/session-work/<run>/`), otherwise a temporary directory outside the checkout. Read the parent from `herdr pane current --current` and record its `pane_id`, `tab_id`, `cwd`, and starting layout. Pass that explicit parent pane ID in **every initial subagent prompt**; a child must never guess how to contact its parent.

#### Build the current-tab layout

Run agents in three waves: the one audit, all drafts, then all verifiers. Before each wave, the current tab must have its original non-fleet panes plus the parent, with no surviving fleet pane from an earlier wave. Preserve any unrelated pane that existed before the run.

For a wave of `K` agents:

1. Create the first subagent pane by splitting the parent vertically into left and right halves. In Herdr, that is `--direction right`:

   ```sh
   herdr pane split --pane <parent-pane> --direction right --ratio 0.5 \
     --cwd <parent-cwd> --no-focus
   ```

2. Keep the returned right pane as `remainder`. To make `K` equal-height rows on the right, repeatedly split `remainder` horizontally with `--direction down`. At each step use `--ratio 1/<remaining-slots>`; the returned pane becomes the next `remainder`. For three agents, the exact verified sequence is:

   ```sh
   # p1 is the right pane returned by the vertical split
   herdr pane split --pane <p1> --direction down --ratio 0.333333 \
     --cwd <parent-cwd> --no-focus    # returns p2, the lower 2/3 remainder
   herdr pane split --pane <p2> --direction down --ratio 0.5 \
     --cwd <parent-cwd> --no-focus    # returns p3
   ```

   This produced right-side heights `19/20/19` in a 58-row live test: equal apart from terminal rounding. Do not repeatedly split the original top pane; split the returned remainder or the rows will not be equal.

3. Name every pane immediately, before starting Claude Code. Labels must identify the assignment without opening the transcript, and carry the same bracketed stage tags as the tab title:

   ```sh
   herdr pane rename <pane> "[running] fleet audit"
   herdr pane rename <pane> "[running] <TICKET> draft"
   herdr pane rename <pane> "[running] <TICKET> verify"
   ```

   Keep the tags live: flip a pane to `[done] <label>` just before you acknowledge its
   handoff, and `[blocked] <label>` when it reports `BLOCKED`, so the right-hand stack
   reads as a status board.

4. Start a uniquely named agent in each named pane, using the recipe resolved in Tooling step 2 — `.fleet`'s `planner.*` when the repo pins one, the table otherwise:

   ```sh
   # Claude Code orchestrator, no .fleet (built-in default):
   herdr agent start <unique-name> --kind claude --pane <pane> -- \
     --model fable --dangerously-skip-permissions
   # OpenCode orchestrator (verified: the TUI accepts both flags):
   herdr agent start <unique-name> --kind opencode --pane <pane> -- \
     -m <provider/model> --auto
   # .fleet pins planner.* — build the argv from the pinned keys instead, e.g. for
   # planner.kind=opencode, planner.model=zai-coding-plan/glm-5.3, planner.flags=--auto:
   herdr agent start <unique-name> --kind opencode --pane <pane> -- \
     -m zai-coding-plan/glm-5.3 --auto
   ```

   Confirm the TUI actually booted (`herdr agent get <name>` shows the agent, not an errored shell) before prompting; an unrecognized flag kills the process silently.

5. Before prompting, inspect `herdr pane layout --pane <parent-pane>` and `herdr pane get <pane>`. Verify every child has the parent's `tab_id` and `cwd`, sits to the right of the parent, has the intended label, and differs in height from its siblings by at most one row. Abort the wave and close only its new shell panes if any check fails.

Agent names must be lowercase, unique, at most 32 characters, and match `[a-z][a-z0-9_-]*`. Keep a manifest of every name, pane ID, label, stage, and artifact path created by this run.

#### Send the complete launch contract first

Every initial prompt must name `fleet-researcher` and include the full lifecycle contract below. Do not send a short task first and add the parent or shutdown rules later. On a non-Claude child harness that may not have `fleet-researcher` installed, the reference is decorative — the prompt must be self-contained, so always paste the full contract regardless of whether you expect the skill to resolve.

```text
Use $fleet-researcher for this assignment.
Agent name: <unique-name>
Pane label: <visible-pane-label>
Stage: <audit|draft|verify>
Scope: <shared-audit|TICKET>
Ticket URL: <direct-url|unavailable>
Parent pane ID: <explicit-parent-pane-id>
Artifact path: <absolute-json-path>
Expected schema (full JSON schema, not only its name): <schema>
Run report: <absolute-append-only-report-path>
Base SHA: <origin/main SHA for this run — read code at this ref only; never checkout, never write in the checkout>
Inputs: <absolute paths plus shared context>
Task: <the complete matching audit, draft, or verify prompt above>

Handoff contract: write and parse the complete artifact, append the run report, then send
HANDOFF_READY <unique-name> <stage> <scope> <absolute-json-path>
to the parent pane with Herdr. Remain open until the parent sends this exact acknowledgement:
Per $fleet-researcher: HANDOFF_ACK <unique-name> <absolute-json-path> — artifact parsed and complete; close your pane with Herdr now.
After that acknowledgement, send HANDOFF_CLOSING to the same parent pane and make
herdr pane close "$HERDR_PANE_ID" your final command. Never close before acknowledgement.
```

Run the same topology as the Workflow branch:

1. **Audit wave:** launch `fp-audit`, label its pane `[running] fleet audit`, and require `audit.json` matching `AUDIT_SCHEMA`. Bound its inputs the same way the Workflow prompt does — name at most six files explicitly and cap whole-file reads — for the reason in "Bound the audit before you launch it". On `HANDOFF_READY`, parse and inspect the artifact. If complete, send the exact `HANDOFF_ACK` from the launch contract and confirm the child reports `HANDOFF_CLOSING` and its pane disappears before building the draft wave. A terminal status without a valid artifact is not completion.
2. **Draft wave:** build `N` equal-height panes on the right, label them `[running] <TICKET> draft`, and launch every `fp-draft-<ticket>` in parallel. Give each the Draft PRD prompt, resolved states, shared context, template, and `audit.json`. Require `<ticket>.draft.json` matching `DRAFT_SCHEMA`, including `originalState`, `loadBearingClaims`, and the complete description. Submit every initial prompt before yielding to pushed handoffs. Validate each handoff, acknowledge it, and let that child self-close. Do not begin verification until every valid draft is received and every acknowledged draft pane has closed.
3. **Verify and publish wave:** rebuild `N` equal-height right-side panes, label them `[running] <TICKET> verify`, and launch fresh `fp-verify-<ticket>` agents. Give each the Verify & publish prompt plus the audit and draft artifact paths. Require `<ticket>.result.json` matching `PUBLISH_SCHEMA`. The verifier, not the draft agent, publishes the description and performs the final state transition. Validate, acknowledge, and let each verifier self-close.

Use `herdr agent prompt <name> "<initial-prompt>"` to submit work atomically. Then rely
on each child appending the durable report and pushing `HANDOFF_READY` or `BLOCKED` to the
explicit parent pane. Do not poll for progress — and never substitute a shell loop
(`for`/`while` + `sleep` checking for the artifact) for waiting: it holds your turn, so
the children's pushed messages queue behind it until the loop times out. For one-shot
confirmation of an immediate
transition you initiated (prompt delivery, pane closure), prefer
`herdr pane wait-output <pane> --regex "<expected text>" --timeout <ms>`; use
`herdr agent wait <name> --until <status> --timeout <ms>` only when the thing you need is
a status transition, not output text. Neither is for watching a child work.

After parsing a complete handoff artifact, acknowledge it with the exact child name and path from the run manifest:

```sh
herdr agent prompt <child-name> 'Per $fleet-researcher: HANDOFF_ACK <child-name> <absolute-artifact-path> — artifact parsed and complete; close your pane with Herdr now.'
```

Do not acknowledge before reading and validating the whole artifact. Acknowledgement authorizes the child to destroy its pane, so a premature ACK discards the correction channel.

Treat `idle` and `done` as settled, inspect `blocked` before answering it, and never treat `unknown` as completion. After any one-shot confirmation wait, confirm with `herdr agent get <name>` and validate the expected artifact; do not infer success from exit status alone.

The parent must not close a healthy child after handoff. The child owns its pane and closes itself only after the parent sends `HANDOFF_ACK`. Confirm closure by checking that the pane ID is absent from `herdr pane layout --pane <parent-pane>`. Leave blocked panes open, report them, and restore any ticket whose draft changed state but whose verifier never published. At the end, verify that every fleet pane is gone and the current tab has returned to its recorded starting layout. Remove the temporary run directory only after the final report no longer depends on it.

## 4. Report what actually changed

The agents' full results are not shown to the user — relay them. On Claude Code, workflow output is truncated in the completion notification, so read the full output file or `journal.jsonl`. On Herdr, read every `*.result.json` artifact rather than summarizing terminal scrollback. Never summarize from a truncated preview or pane transcript; that silently drops whole tickets' findings.

Lead with how many published, then the findings that change what they'd do next:

- **Claims refuted**, especially any that would have caused a bug if built as planned.
- **Tickets whose premise was invalidated** by work that merged after they were written.
- **Tickets that turn out to be already shipped** — those need a status change, not implementation.
- **Duplication or stale surfaces** found along the way.

Distinguish "I verified this" from "an agent reported this." You have not personally re-derived every claim; say which ones you'd check before building on them.

Spot-check at least one published description by reading it back from Linear. A tracker response that errors on size may still have applied the write — verify rather than assume either way.

List the final state of every ticket, and call out any left mid-transition — a ticket stuck in `In Progress` because its publish stage died is the one failure mode of this design, and it needs a human to know about it.

## 5. Hand off

The natural next step is `fleet-dispatch` on the same batch: the ownership table you established here becomes the boundaries in those briefs, and the landmines the verifiers surfaced become the per-ticket warnings. Offer it; don't start it unasked.

Tickets you published are now in the planned-and-ready state, which is exactly what `fleet-dispatch` expects to pick up; it moves them to `In Progress` when it confirms an agent running in a worktree.

The one status decision that stays with the user: a ticket that turns out already shipped. Say so and let them close it — do not mark it `Done` yourself.

## Appendix A: PRD template

Pass this verbatim as `TEMPLATE` (it is the `to-spec` template (formerly `to-prd`), inlined so no cross-skill read is needed):

```markdown
## Problem Statement

The problem that the user is facing, from the user's perspective.

## Solution

The solution to the problem, from the user's perspective.

## User Stories

A LONG, numbered list of user stories. Each user story should be in the format of:

1. As an <actor>, I want a <feature>, so that <benefit>

This list of user stories should be extremely extensive and cover all aspects of the feature.

## Implementation Decisions

A list of implementation decisions that were made. This can include:

- The modules that will be built/modified
- The interfaces of those modules that will be modified
- Technical clarifications from the developer
- Architectural decisions
- Schema changes
- API contracts
- Specific interactions

Do NOT include specific file paths or code snippets. They may end up being outdated very quickly.

Exception: if a prototype produced a snippet that encodes a decision more precisely than prose can (state machine, reducer, schema, type shape), inline it within the relevant decision and note briefly that it came from a prototype. Trim to the decision-rich parts, not a working demo, just the important bits.

## Testing Decisions

A list of testing decisions that were made. Include:

- A description of what makes a good test (only test external behavior, not implementation details)
- Which modules will be tested
- Prior art for the tests (i.e. similar types of tests in the codebase)

## Out of Scope

A description of the things that are out of scope for this PRD.

## Further Notes

Any further notes about the feature.
```

## Appendix B: stage schemas

Pass these verbatim. `originalState`/`finalState` carry whatever the resolved tracker uses — a Linear state name or the GitHub label list.

`AUDIT_SCHEMA`:

```json
{
  "type": "object",
  "required": ["summary", "groundTruth", "expressibility", "risks"],
  "properties": {
    "summary": { "type": "string" },
    "groundTruth": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["claim", "file", "evidence"],
        "properties": {
          "claim": { "type": "string" },
          "file": { "type": "string" },
          "evidence": { "type": "string" }
        }
      }
    },
    "expressibility": {
      "type": "object",
      "required": ["supported", "notes"],
      "properties": {
        "supported": { "type": "boolean" },
        "notes": { "type": "string" }
      }
    },
    "risks": { "type": "array", "items": { "type": "string" } }
  }
}
```

`DRAFT_SCHEMA`:

```json
{
  "type": "object",
  "required": ["ticketId", "originalState", "loadBearingClaims", "descriptionMarkdown"],
  "properties": {
    "ticketId": { "type": "string" },
    "originalState": { "type": "string" },
    "loadBearingClaims": { "type": "array", "items": { "type": "string" } },
    "descriptionMarkdown": { "type": "string" }
  }
}
```

`PUBLISH_SCHEMA`:

```json
{
  "type": "object",
  "required": ["ticketId", "refutedClaims", "published", "finalState", "notes"],
  "properties": {
    "ticketId": { "type": "string" },
    "refutedClaims": {
      "type": "array",
      "items": {
        "type": "object",
        "required": ["claim", "verdict", "evidence"],
        "properties": {
          "claim": { "type": "string" },
          "verdict": { "type": "string", "enum": ["confirmed", "refuted", "unverifiable"] },
          "evidence": { "type": "string" }
        }
      }
    },
    "published": { "type": "boolean" },
    "finalState": { "type": "string" },
    "notes": { "type": "string" }
  }
}
```
