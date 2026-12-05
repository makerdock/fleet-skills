# Instabox substrate

Read this when the run's substrate is **Instabox**: every per-ticket implementation agent
(and, per `fleet-planner` / `fleet-review`, every planning or review agent) runs in its own
Instabox cloud box, never as a herdr worktree or pane on the user's machine. Everything not
contradicted here follows `fleet-deploy`, which follows `fleet-dispatch`: slicing, waves, the
root branch `fleet/<batch-slug>`, ownership boundaries, verification, tracker discipline and
the final root → `main` PR (left to the human) are unchanged.

## Choosing it

Resolution, highest first: explicit instruction in the invocation → `.fleet.local` /
`.fleet` key `deploy.substrate` (`instabox` | `devin` | `local`) → the user's standing rule
("run everything in the cloud") → **`instabox` when a launch route below is available** →
otherwise stop and say which route is missing. Never fall back to local worktrees silently:
the user chose the cloud to keep load off their machine.

## Three launch routes — probe in this order

| Route | Available when | Launch |
|---|---|---|
| **A. Shephrd `spawn_worker`** | the shephrd MCP exposes `spawn_worker` (you are a Shephrd Project agent) | one call per ticket; Shephrd creates the box, branch and Worker |
| **B. Direct `instabox` CLI** | `instabox whoami` succeeds (stored login, or `INSTABOX_API_KEY` with `machines:write`+`machines:delete`) | you create the box and start the agent yourself |
| **C. Ask the Workspace agent** | neither: you are not a Project agent and have no key | send the Workspace agent the briefs and ask it to spawn one cloud Session per ticket (`spawn_session`, runner `cloud`) with the root branch as base |

Facts checked on a stock box (2026-12-05): the `instabox` CLI is installed at
`/usr/local/bin/instabox` but is **not logged in and has no `INSTABOX_API_KEY`**, so route B
does not work out of the box. Route A needs nothing from the user: a Shephrd Project agent
already has `spawn_worker`. Route C is the fallback for a fleet orchestrator running outside
Shephrd.

All routes need the **repo to have a GitHub `origin`**: the box delivers through a pushed
branch and a PR, and nothing on the box is copied back.

## Launch (route A)

One brief per ticket, written per `fleet-deploy` §3 (self-contained; inline acceptance
criteria, ownership table, `## Touches`, landmines, what earlier waves landed, real
verification commands) and capped at 20,000 characters. Differences from the Devin prompt:

- No nonce and no stdout marker. The report channel is `report_to_workspace` plus the PR.
- Tell the Worker: *"You run in an Instabox box. Use the fleet-task skill if the repo carries
  it; otherwise follow this brief. Commit, `git push -u origin HEAD`, open ONE PR into the
  base branch, report with `report_to_workspace` (`pr-opened`, then `done`), and put the PR
  URL in it. Unpushed work is lost when the box goes. Never touch `main`."*
- Media: the repo's own PR rules apply; the Worker's PR body carries its screenshots.

```
spawn_worker(
  title:  "<TICKET> short name",
  brief:  <contents of $SCRATCH/prompts/<TICKET>.md>,
  base:   "fleet/<batch-slug>",           # the PR target; the Worker's branch is cut from it
  branch: "fleet/<batch-slug>/<ticket-slug>",
  runner: "cloud",                        # an error, not a silent local fallback
)  → {workerId, paneId, branch, base, runner, box, note?}
```

Always pass `runner: "cloud"`. Without it Shephrd may run the Worker **locally** when
Instabox is off or capped — which is exactly what this substrate forbids. If the call errors
or `runner` in the result is not `cloud`, treat it as a launch failure (below).

Record `workerId`, `paneId`, `branch`, `box` next to each ticket. Launch the whole wave in
one pass, then move tracker tickets to `In Progress` only for Workers that came up.

## Launch (route B, direct CLI)

```sh
instabox create --name "fleet-<TICKET>" --fail-fast --delete-after 6h \
  --max-run-minutes 240 --auto-suspend 30m --json
instabox exec <machine-id> -- …        # clone the repo, start the agent with the brief
```

`--delete-after` and `--max-run-minutes` are the cost caps. Starting an agent inside the box
(auth, clone, a headless `claude -p` with the brief) is **UNVERIFIED** — nobody has run it
for a fleet; read the output of every step and replace this note with what happened. If you
cannot make it work in two attempts, report that and use route C.

## Launch (route C)

Post the briefs to the Workspace agent (`report_to_workspace`, status `blocked`, `needs`:
"spawn one cloud Session per attached brief, base `fleet/<slug>`, runner cloud; PRs target
the root branch"). Keep the briefs in files the Workspace agent can read, or inline them. Then
treat the resulting Sessions exactly as Workers below.

## Report-back and monitoring

**Never poll.** The push path is the Worker's own `report_to_workspace` (`started`,
`pr-opened`, `blocked`, `done`), which the supervisor relays to you. End your turn and wait.
The sources of truth, in order: **GitHub** (`gh pr list --head <branch> --state all --json
number,baseRefName,headRefOid,url` — the verified head SHA and the PR base, which must be the
root branch; retarget with `gh pr edit <n> --base <root>` otherwise), then CI, then the
Worker's words. Use `read_agent(paneId)` once per ticket, only to read a Worker you have
reason to think is stuck or has gone quiet after the wave's expected time; never in a loop.

How a Worker's report reaches *you* rather than only the Workspace agent is **UNVERIFIED**:
`report_to_workspace` addresses the supervisor. If nothing wakes you, ask the Workspace agent
to message you, and meanwhile check `gh pr list` when the user prompts you. Do not invent a
polling loop to cover the gap.

A Worker that is `blocked` is read with `read_agent`; answer from the ticket or pass a
product decision to the user. Verification (§6), landing (§7) and the final PR are
unchanged: you merge ticket PRs into the root branch from the remote; the root → `main` PR
is raised and left for the human.

## Failure handling

- **Launch refused** (Instabox off, plan cap, box failed to start): stop launching, list the
  tickets that did not start, leave them in their original tracker state, tell the user.
  Do not run a smaller fleet quietly and do not run them locally.
- **Worker silent past the wave's expected time**: `read_agent` once; if it is dead with no
  pushed branch, its work is gone — relaunch the ticket once with the same brief.
- **A box expires after 24 hours** whatever its state: a long wave must have been pushed at
  each milestone. Tell Workers to push early; a Worker that never pushed holds nothing.

## Cost caps

State all of these in the preflight and enforce them:

- **Concurrency**: at most 6 boxes at once (default; `.fleet` `deploy.max_boxes`). Wider
  waves are launched in slices of that size, each slice after the previous one reports.
- **Box lifetime**: boxes are deleted 24 h after creation by Instabox (route A/C; not
  configurable there). Route B sets `--delete-after` and `--max-run-minutes` itself.
- **Size**: default box (4 vCPU / 8 GB). Do not request larger without saying so.
- **Account limits**: `instabox usage` (route B) shows counts; on route A a cap shows up as a
  `note` or error. Quote no prices you have not read.
- **Retries**: one relaunch per ticket; a second failure goes to the user.

## Cleanup

Per ticket, after §8's tracker settlement:

1. Confirm the work is on GitHub: PR exists, head SHA verified, merged or deliberately open.
   A Worker whose work never reached a PR holds the only copy — leave it alone and report it.
2. Route A/C: there is no verified stop/delete tool for Workers. Record every
   `workerId`/`box` in the report; boxes disappear 24 h after creation. If the Workspace
   agent can close a Worker, ask it to. Route B: `instabox rm <id>` only for boxes whose PR
   is verified.
3. Never delete the box this orchestrator runs on, and never a box you did not create for
   this run.

## What must be configured

Route A: **nothing**, provided the Shephrd server has Instabox enabled and not capped. Route
B: a signed-in `instabox` or `INSTABOX_API_KEY` (scopes `machines:read machines:write
machines:delete`) on the orchestrator's box — a credential, the user's to supply. Optional
`.fleet` keys: `deploy.substrate = instabox`, `deploy.max_boxes = 6`.

## Report

As `fleet-deploy`: every Worker/box by id and PR URL with ticket and outcome, what is still
open, and every `UNVERIFIED` line you ran with what actually happened.
