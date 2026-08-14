# fleet-skills

Canonical home for the fleet orchestration agent skills. Each skill is a folder with a `SKILL.md` (Claude Code skill format). Planning agents run on Claude Fable via the Workflow tool; execution agents run Claude Code on Opus in YOLO mode.

## Skills

| Skill | Role |
| --- | --- |
| [fleet-planner](./fleet-planner/SKILL.md) | Turn a batch of Linear tickets into implementation-ready PRDs via parallel planning agents. |
| [fleet-researcher](./fleet-researcher/SKILL.md) | One planning subagent: a single code-grounded audit, PRD draft, or adversarial verification assignment. |
| [fleet-dispatch](./fleet-dispatch/SKILL.md) | Orchestrate several independent tickets in parallel, one Claude Code agent per herdr worktree, each producing its own PR. |
| [fleet-task](./fleet-task/SKILL.md) | One implementation subagent: a single ticket end to end in a dedicated worktree, delivered as one PR. |
| [fleet-review](./fleet-review/SKILL.md) | Review every PR a fleet run produced in one pass, including cross-PR checks (merge order, ownership boundaries, duplication). |

## Installation

`~/.claude/skills/fleet-*` are symlinks into this repo, so editing here updates Claude Code immediately:

```sh
for s in fleet-dispatch fleet-planner fleet-researcher fleet-review fleet-task; do
  ln -sfn ~/Documents/code/fleet-skills/$s ~/.claude/skills/$s
done
```
