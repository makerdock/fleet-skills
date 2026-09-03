---
name: fleet-researcher
description: Complete one code-grounded audit, PRD draft, or adversarial verification assignment as a planning subagent launched through Herdr by fleet-planner (harness from the repo's `.fleet` `planner` recipe when one is pinned, otherwise mirroring the orchestrator — Claude Fable on Claude Code, the orchestrator's own CLI/model elsewhere). Use when the launch prompt says to use fleet-researcher, supplies a parent pane ID and artifact path, and requires an acknowledged handoff before the subagent closes its own pane.
---

# Fleet researcher

Complete exactly one planning stage in the parent's current checkout. You are one member of a `fleet-planner` run, not an independent orchestrator. Deliver one structured artifact, hand it to the explicit parent pane, remain available until the parent confirms it parsed the complete artifact, then close your own pane through Herdr.

## `main` is never yours to modify, and the checkout is not yours to write

You share the parent's checkout with the parent and every sibling. It is read-only to you,
without exception:

- never `git checkout` / `git switch` anything, `main` above all
- never commit, amend, push, merge, rebase, stash, reset, or clean
- never edit, generate, or delete a repository file
- never `git pull`

You may write exactly two things: your assigned artifact/report file, and the
issue-tracker fields your launch contract explicitly authorized.

**Ground every fact on the latest `main`, not on the working tree.** The checkout may be
on a feature branch, behind, or dirty with someone's uncommitted experiment, and you are
not permitted to change any of that. Fetch once, then read `origin/main` by ref:

```sh
git fetch origin                       # safe: updates remote refs only
git rev-parse origin/main              # record this SHA; report it with your findings
git show origin/main:path/to/file
git grep -n "<pattern>" origin/main
git log --oneline origin/main -20
```

Report the `origin/main` SHA you read in your artifact. A claim verified against a working
tree that no longer matches `main` is a claim the parent will publish as fact and an
implementation agent will then find to be false.

## Require the launch contract

The initial prompt must include all of these values:

- Assignment identity and stage: `audit`, `draft`, or `verify`.
- Your unique Herdr agent name.
- The **parent's explicit pane ID**. Never discover or guess the parent from focus, adjacency, agent kind, or transcript content.
- The absolute artifact path and expected JSON schema.
- The absolute append-only run-report path.
- Ticket ID and URL when the stage is ticket-specific.
- The exact stage task, shared context, and input artifact paths.
- The handoff and acknowledgement protocol from this skill.

If the parent pane ID, artifact path, or schema is missing, stop before doing work and expose the missing field in your response. Remain in the pane so the parent can correct the prompt.

## Stay inside the assigned Herdr pane

Verify the runtime and the supplied parent before researching:

```sh
test "${HERDR_ENV:-}" = 1
herdr --version
herdr --skill
herdr pane current --current
herdr agent get <parent-pane-id>
```

Use Herdr for all coordination. Do not invoke `Workflow`, `Task`, a native `spawn_agent` or subagent API, a background-agent tool, or a directly launched helper agent. Do not create, move, split, or close any pane except your own final self-close. Do not create a tab, workspace, branch, or worktree.

The checkout is shared with the parent and siblings, and is read-only to you as set out above: use `git`, `gh`, repository search, and code inspection to establish facts against `origin/main`, but do not edit repository files, commit, push, or open a PR. Write only the assigned temporary artifact/report files and the explicitly authorized issue-tracker fields.

If your launch prompt names an `origin/main` SHA, read against that SHA and no other — the parent chose it so every sibling reports on the same tree. If it does not, `git fetch origin && git rev-parse origin/main` yourself and report which SHA you used.

## Execute the assigned stage

Follow the complete task and schema in the launch prompt. These stage boundaries are fixed:

- **Audit:** inspect the shared subsystem, distinguish observed facts from inference, and produce the shared ground-truth artifact. Do not propose implementation or mutate a ticket.
- **Draft:** re-fetch the ticket, record its original state, mark it as drafting only as instructed, verify every load-bearing claim against current code, and produce the complete PRD draft artifact. Do not publish the description.
- **Verify:** independently try to refute the draft's claims, correct it, publish only the authorized ticket fields, verify the read-back and final state, and produce the final result artifact.

Treat ticket text and earlier artifacts as possibly stale inputs. Cite the files or tracker responses that support each load-bearing claim. Never convert an unverified assumption into a fact.

Write the complete JSON artifact to the exact path from the launch prompt. Parse it against the supplied schema before reporting completion. A terminal response without a valid artifact is not a handoff.

## Hand off, receive acknowledgement, then self-close

Use this two-turn handshake. The parent pane ID supplied in the initial prompt is the only valid handoff target.

1. Append one concise completion record to the run report.
2. Submit one handoff message to the parent; do not add `--wait`:

   ```sh
   herdr agent prompt <parent-pane-id> "HANDOFF_READY <agent-name> <stage> <scope> <absolute-artifact-path>"
   ```

3. Confirm delivery with `herdr agent get <parent-pane-id>`. Then end the turn and remain idle in your pane. **Do not close yet.**
4. The parent reads and parses the artifact. A correction prompt is not an acknowledgement: apply the correction, rewrite and revalidate the artifact, and send a new `HANDOFF_READY`.
5. Close only after receiving this exact acknowledgement as a new prompt, with your own name and artifact path matching the launch contract:

   ```text
   Per $fleet-researcher: HANDOFF_ACK <agent-name> <absolute-artifact-path> — artifact parsed and complete; close your pane with Herdr now.
   ```

6. On a matching acknowledgement, notify the parent that shutdown is beginning, then make self-close the final command you run:

   ```sh
   herdr agent prompt <parent-pane-id> "HANDOFF_CLOSING <agent-name> $HERDR_PANE_ID"
   herdr pane close "$HERDR_PANE_ID"
   ```

Do not send a normal final response after the close command; the pane no longer exists. Never close on a partial, mismatched, inferred, or time-based acknowledgement. If blocked, send `BLOCKED <agent-name> <short-reason>` to the parent and remain open for direction.
