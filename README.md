# fleet-skills

Canonical home for the fleet orchestration agent skills. Each skill is a folder with a `SKILL.md`.

`fleet-dispatch` depends on the `to-issues` skill for slicing (from the [Matt Pocock engineering skills](https://github.com/mattpocock/skills); run `/setup-matt-pocock-skills` once per repo to configure its tracker). It supplies the vertical-slice decomposition and `Blocked by` edges; `fleet-dispatch` layers the file-collision graph and wave scheduling on top. The fleet mirrors the orchestrating session's harness and model: on Claude Code, planning agents run Fable via the Workflow tool and execution agents run Opus in YOLO mode; on other hosts (e.g. OpenCode), Herdr panes run the same CLI/model as the orchestrator. Trackers: Linear via MCP, or GitHub issues via `gh` with labels as the state machine.

## The one invariant

**No fleet skill ever modifies the `main` branch, and none of them write in the user's primary checkout.**

- Orchestrators (`fleet-planner`, `fleet-dispatch`, `fleet-review`) read only. `git fetch` is the only main-related command they run — never `git pull`, never `git checkout main`, never a local merge or push to `main`.
- Planning is grounded on the latest `origin/main`, read by ref (`git show origin/main:<path>`, `git grep <pat> origin/main`) and pinned to one SHA for the whole run, so every subagent reports against the same tree.
- All writes happen in an isolated tree: a git worktree on its own branch (`fleet-task`) or a cloud sandbox (`fleet-deploy`), delivered as a PR.
- `main` advances exactly one way: a PR merges on the remote.

This holds on every harness — Claude Code, OpenCode, Herdr panes, Daytona sandboxes.

## Skills

| Skill | Role |
| --- | --- |
| [fleet-planner](./fleet-planner/SKILL.md) | Turn a batch of tracker tickets (Linear or GitHub issues) into implementation-ready PRDs via parallel planning agents. |
| [fleet-researcher](./fleet-researcher/SKILL.md) | One planning subagent: a single code-grounded audit, PRD draft, or adversarial verification assignment. |
| [fleet-dispatch](./fleet-dispatch/SKILL.md) | Slice a plan into issues with `to-issues`, derive a blocks/collides dependency graph, schedule it into conflict-free waves, and run each wave in parallel — one agent per herdr worktree, each producing its own PR. |
| [fleet-task](./fleet-task/SKILL.md) | One implementation subagent: a single ticket end to end in a dedicated worktree, delivered as one PR. |
| [fleet-review](./fleet-review/SKILL.md) | Review every PR a fleet run produced in one pass, including cross-PR checks (merge order, ownership boundaries, duplication). |
| [install-fleet](./install-fleet/SKILL.md) | Install every fleet skill into each harness present on this machine and reconcile herdr's agent-state integrations. Doubles as a drift doctor. |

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
