---
name: fleet-review
description: |
  Review every PR a fleet-dispatch run produced, in one pass — a Workflow fan-out of one subagent per PR per dimension, plus the cross-PR checks a single-branch review cannot make: measured merge-order simulation, ownership-boundary violations, and two agents inventing the same thing twice. Audits each agent's own verification claims rather than believing them. For an iOS app, frontend PRs also get a device pass in a `devin --cloud` session switched to macOS (`/platform macos`) before the prompt is pasted. Use when a fleet has finished and the user wants the PRs checked before landing, or asks to "review what the agents did", "review these PRs", or "check the fleet's work".
allowed-tools:
  - Bash
  - Read
  - Write
  - Edit
---

# Fleet review

**Substrate.** On an Instabox run (`fleet-deploy/instabox.md`), review agents are cloud Workers
(`spawn_worker(runner: "cloud")`, base = the root branch) that read PRs through `gh` and
return findings as a PR comment or a pushed artifact on a scratch branch; the cross-PR merge
simulation runs in a Worker's own clone, never on the user's machine.

You review a finished fleet. You do not implement fixes and you do not merge — you establish which of the N PRs are true, which two of them will destroy each other on contact, and in what order they should land. `fleet-dispatch` does the landing.

This exists because reviewing N sibling PRs one at a time misses the entire class of defect that only appears *between* them. Use `/code-review` for one branch; use this when a fleet produced several at once.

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

## An agent's report is a claim, not evidence

Every PR here was written by an agent that also wrote its own PR body, recorded its own test results, and decided for itself when it was done. Nothing in that loop is independent, so nothing in it is evidence.

Read the head SHA from `gh`, never from the report file. Re-run the quoted test command rather than reading its quoted output. `fleet-task` §7 has each agent append `- <TICKET> | <branch> | <sha> | <PR URL> | tests: <cmd> -> <result>` to a shared report file — treat every field on that line as a hypothesis to check, and reconcile the set of report lines against the set of real PRs in both directions.

The same discipline binds you. Your subagents' findings are also claims. Keep "I verified this" and "a subagent reported this" separate all the way to the user.

## What this delegates

**The smell baseline belongs to `code-review`.** That skill's §3 carries the twelve Fowler smells plus the two rules that bind them — the repo overrides the baseline, and every smell is a labelled judgement call, not a violation. Do not restate it here; a second copy drifts from the first.

Resolve the active `code-review` skill's `SKILL.md` from the host's skill catalog,
then point the standards subagent at that file rather than pasting the list:

```
Read <resolved-code-review-SKILL.md> and apply the smell baseline in its section 3,
including the repo-overrides and judgement-call rules. IGNORE the rest of that file — its
§1 fixed-point question, its §2 spec hunt, its §4 instruction to spawn its own sub-agents,
and its report format. You are a Workflow subagent: you cannot ask the user anything and
you must not spawn agents.
```

That carve-out is not optional. `code-review` is an orchestrator skill — read whole, it tells a subagent to ask the user for a fixed point and to fan out its own `Agent` calls, neither of which works inside a Workflow.

**Spec source is overridden.** `code-review` §2 resolves specs from commit refs and `docs/agents/issue-tracker.md`. A fleet PR's spec is a Linear ticket. Fetch each ticket yourself and pass the body inline, so no subagent goes hunting and half the batch gets audited against the wrong thing.

**`[release]` markers belong to `ship-testflight`.** If any PR in the batch carries one, hand it to that skill and do not clear it for merge until its signing preflight has passed. The only rule that is yours: at most one `[release]` marker across N PRs.

Do not wire in `review`, `audit`, or `critique`. `review` drives `AskUserQuestion` per finding, and `audit`/`critique` open with a mandatory `/impeccable` and want a browser tab each — none of which survives N-way parallel non-interactive execution. Offer them as a follow-up on UI-touching PRs.

## 0. Reconcile the batch before reviewing it

Do this in Bash, before the workflow. It is cheap, and it decides what the workflow is even reviewing.

**Every dispatched ticket, not every PR.** A ticket whose agent died produces no PR, so a PR-keyed review never sees it — and that is a finding about the fleet, not about a diff. For each dispatched ticket with no open PR:

```sh
gh pr list --head "<branch>" --state all --json number,state,title   # --state all: default hides merged
git -C <worktree> status --porcelain                                  # uncommitted work
git -C <worktree> log --oneline origin/main..<branch>                 # committed, never PR'd
herdr agent read <pane> --source recent-unwrapped --lines 200         # how it died
```

Unpushed commits or a dirty tree mean real work is stranded. Say so loudly — `fleet-dispatch` §8 deliberately refuses to clean up a worktree in that state, so it will sit there until someone looks.

**Smoke-test the claims dimension once, before staffing it.** The `claims` dimension re-runs each PR's verification, and it is the most expensive dimension and the one most likely to produce confident garbage. A linked worktree may have no `node_modules`, in which case every claims agent reports a failure that is an artifact of the checkout, not the code. Run the gates once in one worktree first. If they cannot run there, either fix it once centrally or drop the dimension — and then `claims` findings are **not** merge blockers this run. Say which.

**Measure the merge order; do not predict it.** An LLM ranking a findings list is not a merge order. Simulate it, in Bash, and feed the measured result into the workflow.

Simulate against the branch the PRs will actually merge into — their `baseRefName`. For a `fleet-dispatch` run that is the run's root branch (`fleet/<batch-slug>`), not `main`: substitute `origin/<root>` for every `origin/main` below, and in the §0 stranded-work check. Simulating against `main` would miss everything earlier waves already landed on the root.

```sh
# Fetch every head under a private namespace — no branches, no remotes, no checkout
git fetch -q origin "pull/<n>/head:refs/fleet-review/pr-<n>" --force

# Does it merge into main at all? Purely in-memory; the index and worktree are untouched.
git merge-tree --write-tree origin/main refs/fleet-review/pr-<n>      # exit 0 = clean

# Pairwise: land A, then B onto the result. This is the only correct pairwise test —
# testing B against main alone tells you nothing about what A did to it.
treeA=$(git merge-tree --write-tree origin/main refs/fleet-review/pr-<a>)
cA=$(git commit-tree "$treeA" -p origin/main -p refs/fleet-review/pr-<a> -m "sim: land <a>")
git merge-tree --write-tree "$cA" refs/fleet-review/pr-<b>            # exit != 0 = A then B conflicts
```

Verified on git 2.50.1. Clean up the refs when you are done (`git update-ref -d refs/fleet-review/pr-<n>`).

This is the whole reason the simulation is built out of `merge-tree` and `commit-tree` rather than trial merges: it answers “would these land cleanly?” **without checking anything out, moving any branch, or touching the index or working tree**. Never simulate a landing by actually merging into `main` and undoing it afterwards — a reset that races with anything else in the checkout is exactly the damage the rule above exists to prevent. The private `refs/fleet-review/*` namespace is safe for the same reason: it creates no branches and no remotes.

Also worth a single pass up front, because they are greps rather than judgement: which PRs touch the same files (`gh pr view <n> --json files`), and whether two branches each added the same migration number.

## 1. Snapshot the PRs

Verified against **gh 2.89.0**:

```sh
# Call this TWICE — GitHub computes mergeability lazily and the first call warms it up,
# so a first-call UNKNOWN is not a real answer.
gh pr list --state open --limit 50 \
  --json number,title,headRefName,headRefOid,baseRefName,mergeable,mergeStateStatus,isDraft,changedFiles,statusCheckRollup

gh pr view <n> --json files -q '.files[]|"\(.additions)\t\(.deletions)\t\(.path)"'
gh pr checks <n> --json name,state,bucket,workflow,link   # bucket normalises to pass|fail|pending|skipping|cancel
```

Do **not** use `gh pr diff --exclude` — a scout reproduced it dropping 13 files to 2 on two separate PRs, even with a non-matching pattern. Filter the file list yourself.

Green CI is not verification. Check what this repo's workflows actually run before treating a green check as coverage of anything.

## 2. The real verification gates

**Root `pnpm test` and `pnpm typecheck` are both broken** and will not tell you the code is bad — they die before running anything. Both are `pnpm env:check && turbo run <task>`, and `env:check` fails on clean `main` (30 violations as of `ded07708`). CI works around this by calling turbo directly. Confirmed by reading `package.json` on 2026-08-10:

```sh
npx turbo run typecheck --force    # the real gate. ~14s, 7 tasks, 4 packages run tsc
npx turbo run test --force         # the real gate, identical to CI
npx turbo run lint --force         # `pnpm lint` is fine — it has no env:check guard
```

**`--force` is not optional.** Turbo's cache returns `FULL TURBO` in ~22ms without executing anything. A cached pass is verification theatre — it proves the last run passed, on possibly different code.

Typecheck is a separate gate from tests, always. A duplicate object key passes at runtime because the last key wins, and fails `tsc` — which is exactly what rebasing sibling branches produces.

## 3. The workflow

Invoking this skill is the user's opt-in to multi-agent orchestration. **Tell them the agent count before launching**: roughly `4N + C + 3 + 1` — four dimensions per PR, one verifier per candidate blocking finding, three cross-PR lenses, one synthesis. A four-PR fleet is ~25 agents. A twelve-PR fleet is ~70, and at that size ask before spending it. Add `+ D` Devin Cloud macOS sessions when §3a applies — one per iOS frontend PR — and say that number too.

If `fleet-dispatch` handed you this batch from a **preapproved run** (its §Preapproved runs), state the counts and proceed; do not ask, at any size. Preapproval reaches you only through that handoff or the user's own words in this invocation — never infer it.

```js
export const meta = {
  name: 'fleet-review',
  description: 'Review N sibling PRs across dimensions, then across each other',
  phases: [
    { title: 'Per PR', detail: 'four dimensions per PR, independently' },
    { title: 'Verify', detail: 'adversarially refute each candidate blocking finding' },
    { title: 'Cross-PR', detail: 'what only shows up between branches' },
    { title: 'Synthesis', detail: 'one ranked verdict' },
  ],
}

const PRS = (args && args.prs) || []            // [{ number, ticket, branch, ticketBody, brief }]
const OWNERSHIP = args.ownership                 // the table fleet-dispatch put in every brief
const SIM = args.mergeSimulation                 // MEASURED in step 0 — never inferred here
const CLAIMS_OK = args.claimsDimensionUsable     // false => claims findings are non-blocking

const DIMS = ['scope', 'spec', 'standards'].concat(CLAIMS_OK ? ['claims'] : [])

phase('Per PR')
const perPr = await pipeline(
  PRS,
  (pr) => parallel(DIMS.map((d) => () =>
    agent(brief(d, pr, OWNERSHIP), { label: `${d}:#${pr.number}`, phase: 'Per PR', schema: FINDINGS })
  )),
  // Verification rides the same pipeline — PR #1's findings get refuted while #2 is
  // still being reviewed. No barrier, so a slow PR does not hold up a fast one.
  (results, pr) => parallel(
    results.filter(Boolean).flatMap((r) => r.findings).filter((f) => f.blocking).map((f) => () =>
      agent(`Try to REFUTE this finding against the code. Default to refuted when you
              cannot confirm it. <finding>${JSON.stringify(f)}</finding>`,
        { label: `verify:#${pr.number}`, phase: 'Verify', schema: VERDICT })
        .then((v) => ({ ...f, pr: pr.number, refuted: !v || v.refuted }))
    )
  ),
)

// THE ONE BARRIER, and it is a real one: a cross-PR lens is defined by comparing every
// PR against every other. It cannot start on partial input — that is the difference
// between a genuine barrier and laziness about flattening an array.
phase('Cross-PR')
const survived = perPr.flat().filter(Boolean).filter((f) => !f.refuted)
const cross = await parallel(['collision', 'duplication', 'contradiction'].map((lens) => () =>
  agent(crossBrief(lens, PRS, survived, SIM, OWNERSHIP),
    { label: `cross:${lens}`, phase: 'Cross-PR', schema: FINDINGS })
))

phase('Synthesis')
const verdict = await agent(
  `Rank these findings and produce a merge order. The order must follow the MEASURED
   simulation in <sim>, not your own judgement of which PR looks riskiest.
   <sim>${JSON.stringify(SIM)}</sim>
   <findings>${JSON.stringify({ perPr: survived, cross: cross.filter(Boolean) })}</findings>`,
  { label: 'synthesis', phase: 'Synthesis', schema: VERDICT_SCHEMA },
)

return { verdict, perPr: survived, cross: cross.filter(Boolean), simulation: SIM }
```

Contract details that bite:

- **`opts.phase` on every `agent()` inside `pipeline`/`parallel`.** The global `phase()` is shared mutable state; without the explicit option, concurrent stages race and findings land in the wrong progress group.
- **`agent()` returns `null`** when a subagent dies or the user skips it. `.filter(Boolean)` before touching results, every time — a fleet review that silently drops a PR is worse than one that fails.
- **Plain JavaScript.** No type annotations; `Date.now()`, `new Date()` and `Math.random()` throw. Stamp times after the workflow returns.
- **The result is not shown to the user, and the completion notification truncates it.** Read the full output file or `journal.jsonl` before writing your summary, or you will drop whole PRs' findings and never know.
- Concurrency caps at `min(16, cores-2)`; a 70-agent run queues rather than stampedes.

## 3a. iOS frontend PRs get a device pass on a macOS Devin Cloud session

Workflow subagents read diffs. None of them can see a screen, so a PR that compiles, passes
its tests, and renders a broken view goes through all four dimensions clean. When both of
these hold, the PR also gets a device pass:

- **The repo is an iOS app** — an `.xcodeproj`/`.xcworkspace`, a native `ios/` directory,
  or an Expo/React Native app with an iOS target.
- **The PR is a frontend change** — its file list (`gh pr view <n> --json files`) touches
  views, screens, components, navigation, styles, or assets. A PR that is only API,
  data-layer, config, or test code does not qualify, in an iOS repo or anywhere else.

One `devin --cloud` session per qualifying PR. Launch them **before** the Workflow so the
two overlap. The order inside each session is fixed, because the OS is locked by the first
message and cannot be changed afterwards:

```sh
herdr pane split --current --direction right --no-focus
herdr pane rename <pane> "[review] PR #<n> device pass"

# 1. the cloud REPL, bare — never -p or --prompt-file, which send the first message at once
herdr pane run <pane> "devin --cloud"

# 2. FIRST thing typed into the session: switch it to the macOS VM
herdr pane run <pane> "/platform macos"
herdr pane send-keys <pane> enter
herdr pane read <pane> --source recent-unwrapped --lines 40   # must show macOS selected

# 3. only then, paste the full prompt
herdr agent prompt <pane> "$(cat "$SCRATCH/prompts/review-pr-<n>.md")"
```

Read the pane after step 2 before doing step 3. If `/platform` opens a picker, choose macOS
in it. If macOS is not offered, **do not send the prompt** — close the pane and record that
the device pass did not run for that PR. A simulator check done on Linux is not a check.

**The full prompt** is the "Review a pull request" shape from
[`../fleet-dispatch/devin-prompts.md`](../fleet-dispatch/devin-prompts.md), with the Devin
Cloud reporting block. It must stand alone — the VM sees nothing on your disk:

- the repository, the PR number, and the head SHA you read from `gh`
- the ticket body and acceptance criteria, inline
- the repo's own build-and-run steps for the Simulator, from its `AGENTS.md`
- which screens and flows the diff changed, and what each should now do
- read-only: no commits, no pushes, no PR comments, no approval, no closing
- record the run, and return findings as a list — screen, what is wrong, evidence, and
  whether it contradicts the ticket — followed by the handoff marker

Everything else about driving the session — the nonce and why the assembled marker must
not appear in the prompt, the watcher, reattaching to a session whose pane died, denying a
request to use your local machine, and accounting for sessions at the end — is
`fleet-deploy` §3–§5 and §8. Follow it there rather than from a second copy here.

Device findings are claims like every other subagent's. Look at the recording or
screenshots yourself before one blocks a merge. If a session has not reported by the time
the Workflow's synthesis is in, say "device pass still running for #<n>" in the report;
do not hold the rest of the review for it, and do not report the PR as device-checked.

## 4. What only shows up between branches

These are the reason this skill exists. None are visible reviewing one PR.

- **Collision** — two PRs setting the same constant to different values, each with a test asserting its own value. Both PRs are individually correct and green. There is no resolution that keeps both, so this is a decision to surface, not a bug to file.
- **Silent auto-merge** — git merges duplicate declarations without conflict when two branches add the same symbol in different hunks, *sometimes with different values*. The damage is outside the conflicted region, which is why a clean rebase is not evidence. Grep for duplicate `const`/mock declarations after any simulated merge that touched shared files.
- **Ownership violation** — the non-owner redefined the owner's surface instead of appending to it. Check against the table `fleet-dispatch` put in every brief; a violation here is what turns four mergeable PRs into four days of conflict archaeology.
- **Duplicate invention** — two agents independently wrote the same helper under different names, because neither could see the other. Nothing is broken and nothing conflicts; you simply merge two implementations of one thing and live with both forever unless someone notices now.
- **Dropped prose** — prompt and documentation text has no compiler, so a paragraph lost in a merge fails silently in production. Count markers on both sides rather than eyeballing the diff.

## 5. What blocks a merge

Be strict about the difference between a defect and a preference, because a false blocker costs an agent a rerun and costs you credibility.

**Blocks:** an ownership violation; a collision with no resolution; a scope breach that drags unrelated files into the diff; a spec finding where the PR does not do what the ticket asked; a `claims` finding where stated verification does not reproduce — *unless* the §0 smoke test failed, in which case claims findings are advisory and you say so; a §3a device finding you confirmed from the evidence where the app does not build, crashes on a changed screen, or visibly fails an acceptance criterion.

**Does not block:** smell-baseline judgement calls, a device finding about look and feel that the ticket does not specify, pre-existing failures the agent inherited and declared, and anything a verifier refuted. Refuted findings still get reported, marked refuted — the user should see what was considered and dismissed.

## 6. Tracker state — you own exactly one transition

`fleet-dispatch` owns the ticket lifecycle and holds the recorded original states. Do not duplicate its rows; you will overwrite them in the same session.

**Yours: `In Review` → `Todo`, only on a confirmed blocking finding**, with a comment naming the finding and the evidence. That is the whole mandate. Merged, stranded, no-PR and never-started tickets are `fleet-dispatch` §8's, and a passing review changes nothing — the ticket stays in `In Review` until something lands.

Do not dispatch rework yourself. `fleet-task` unconditionally opens a *new* PR and re-sets the ticket to `In Review`, so pointing it at an existing branch undoes the move you just made and duplicates the PR. Hand the blocking findings back to `fleet-dispatch`, which owns panes and briefs, and let it decide.

## 7. Report

Lead with the merge order and what blocks it. Then, per PR: verdict, blocking findings with evidence, refuted findings marked as such.

State plainly which dimensions actually ran — if the claims smoke test failed, the sentence "verification was not re-run this pass" belongs near the top, not in a footnote. A review that quietly skipped its most important dimension while reporting a clean bill is the worst output this skill can produce. The same goes for the §3a device pass: for each iOS frontend PR, say whether it ran on macOS, is still running, or did not run and why, and list each session's URL.

Separate what you verified from what a subagent reported. You did not personally re-derive 70 agents' findings; say which ones you would check before acting on them.

## Things that reliably go wrong

- **The merge order gets predicted instead of measured.** An LLM handed a findings list will happily produce a confident ordering that no simulation supports. If `args.mergeSimulation` is empty, the order is fiction — go back to step 0.
- **A green PR is treated as a verified PR.** CI here does not run everything, and turbo's cache makes a local re-run return `FULL TURBO` in 22ms without executing a thing.
- **A worktree without `node_modules` fails every gate**, and four claims agents each report it as a code failure. Smoke-test once first.
- **`mergeable: UNKNOWN` is read as a conflict.** It means GitHub has not computed it yet. Call `gh pr list` twice.
- **The reviewer inherits the fleet's blind spot.** Every subagent sees one PR, exactly like the agent that wrote it. Whatever N agents all got wrong the same way, N reviewers will confirm. The cross-PR phase is the only place that breaks, which is why it is a barrier and not an afterthought.
