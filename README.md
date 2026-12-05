# fleet-skills

Canonical home for the fleet orchestration agent skills. Each skill is a folder with a `SKILL.md`.

`fleet-dispatch` depends on the `to-tickets` skill for slicing (from the [Matt Pocock engineering skills](https://github.com/mattpocock/skills); run `/setup-matt-pocock-skills` once per repo to configure its tracker). It supplies the vertical-slice decomposition and `Blocked by` edges; `fleet-dispatch` layers the file-collision graph and wave scheduling on top. By default the fleet mirrors the orchestrating session's harness and model: on Claude Code, planning agents run Fable via the Workflow tool and execution agents run Opus in YOLO mode; on other hosts (e.g. OpenCode), Herdr panes run the same CLI/model as the orchestrator. A repo can pin its own per-role recipe in a committed `.fleet` file instead (see [Project config](#project-config)). Trackers: Linear via MCP, or GitHub issues via `gh` with labels as the state machine.

## The one invariant

**No fleet skill ever modifies the `main` branch, and none of them write in the user's primary checkout.**

- Orchestrators (`fleet-planner`, `fleet-dispatch`, `fleet-review`) read only. `git fetch` is the only main-related command they run — never `git pull`, never `git checkout main`, never a local merge or push to `main`.
- Planning is grounded on the latest `origin/main`, read by ref (`git show origin/main:<path>`, `git grep <pat> origin/main`) and pinned to one SHA for the whole run, so every subagent reports against the same tree.
- All writes happen in an isolated tree: a git worktree on its own branch (`fleet-task`) or a cloud sandbox (`fleet-deploy`), delivered as a PR.
- `main` advances exactly one way: a PR merges on the remote.

This holds on every harness — Claude Code, OpenCode, Herdr panes, Devin Cloud sessions.

## Skills

| Skill | Role |
| --- | --- |
| [fleet-planner](./fleet-planner/SKILL.md) | Turn a batch of tracker tickets (Linear or GitHub issues) into implementation-ready PRDs via parallel planning agents. |
| [fleet-researcher](./fleet-researcher/SKILL.md) | One planning subagent: a single code-grounded audit, PRD draft, or adversarial verification assignment. |
| [fleet-dispatch](./fleet-dispatch/SKILL.md) | Slice a plan into issues with `to-tickets`, derive a blocks/collides dependency graph, schedule it into conflict-free waves, and run each wave in parallel — one agent per herdr worktree, each producing its own PR. |
| [fleet-task](./fleet-task/SKILL.md) | One implementation subagent: a single ticket end to end in a dedicated worktree, delivered as one PR. |
| [fleet-review](./fleet-review/SKILL.md) | Review every PR a fleet run produced in one pass, including cross-PR checks (merge order, ownership boundaries, duplication). |
| [install-fleet](./install-fleet/SKILL.md) | Install every fleet skill into each harness present on this machine and reconcile herdr's agent-state integrations. Doubles as a drift doctor. |

## Running in the cloud (Instabox)

Per-ticket, planning and review agents can run in Instabox cloud boxes instead of local herdr worktrees, so a fleet no longer loads the user's machine. Inside Shephrd the orchestrator calls `spawn_worker(runner: "cloud", base: fleet/<slug>)` once per ticket and needs no configuration; outside it, a signed-in `instabox` CLI or the Workspace agent is needed. See [fleet-deploy/instabox.md](./fleet-deploy/instabox.md).

## Project config

A repo the fleet operates on can pin its own agent recipe in a `.fleet` file at its root, so "run the execution fleet on OpenCode GLM" survives across dispatches instead of being re-stated in natural language every time. Plain text, one `key = value` per line, `#` comments; the skills read it with `grep`/`sed`, never a parser. One key triplet per role:

| keys | role |
| --- | --- |
| `planner.kind` / `planner.model` / `planner.flags` | fleet-planner's research/draft/verify subagents |
| `task.kind` / `task.model` / `task.flags` | fleet-dispatch's execution agents |
| `review.*` | fleet-review agents |
| `deploy.*` | fleet-deploy agents; `deploy.substrate` (`instabox` \| `devin` \| `local`) and `deploy.max_boxes` (default 6) pick and cap the cloud substrate |
| `default.*` | fallback for any role not given its own keys |
| `<role>.fallback.*` | a second recipe for that role, taken only when the primary cannot run |

`kind` is a `herdr agent --kind` value, `model` is passed to that CLI's model flag, and `flags` is appended verbatim to the launch argv — which is where the unattended flag lives: a `.fleet` that sets `kind` must also carry the right unattended flag for that CLI, or the fleet hangs on a permission prompt nobody is watching.

Resolution, highest wins: an explicit instruction in the invocation → `.fleet.local` (personal, gitignored) → `.fleet` `<role>.*` → `.fleet` `default.*` → the built-in mirror-the-orchestrator default. `.fleet` itself is committed, so a team shares one recipe. If `.fleet` names a `kind` herdr does not have, the orchestrator stops and says which key is wrong — it never silently falls back to a different engine. A role may declare its own `<role>.fallback.*` recipe, which is not a silent fallback because the repo pinned it: it is taken only when the primary cannot run — the CLI will not start, or the provider is out of credits, rate-limited, or down — never because the primary produced weak work, and every switch is announced.

```
# .fleet — fleet agent recipe for this repo
# Planning stays on Claude Fable; execution runs OpenCode GLM via the Z.AI coding plan.

planner.kind  = claude
planner.model = fable
planner.flags = --dangerously-skip-permissions

task.kind  = opencode
task.model = zai-coding-plan/glm-5.3-flash
task.flags = --auto

# Taken only if the Z.AI plan is unavailable, never because the output was weak.
task.fallback.kind  = claude
task.fallback.model = opus
task.fallback.flags = --dangerously-skip-permissions
```

Full grammar, resolution order, failure modes, and worked examples: [docs/SPEC_fleet-project-config.md](./docs/SPEC_fleet-project-config.md).

## Installation

```sh
./install-fleet/scripts/fleet-install.sh          # doctor: what's drifted, changes nothing
./install-fleet/scripts/fleet-install.sh --apply  # install everywhere
```

`install-fleet` detects which harnesses are actually on this machine, installs every
`fleet-*` skill into each one, and reconciles herdr's per-harness agent-state
integrations. It symlinks into the live checkout where the host follows symlinks, and
keeps real copies in sync where it does not (OpenCode). Re-run the doctor after editing a
skill; it exits non-zero on drift, so it works in CI or a pre-commit hook.

The skill list is discovered by glob, never hardcoded. The previous version of this
section was a hand-maintained `for` loop naming five skills, which is how `fleet-deploy`
came to be missing from `~/.claude/skills` after it was added on 2026-08-29.
