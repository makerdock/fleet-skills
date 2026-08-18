# fleet-skills

Canonical home for the fleet orchestration agent skills. Each skill is a folder with a `SKILL.md`. The fleet mirrors the orchestrating session's harness and model: on Claude Code, planning agents run Fable via the Workflow tool and execution agents run Opus in YOLO mode; on other hosts (e.g. OpenCode), Herdr panes run the same CLI/model as the orchestrator. Trackers: Linear via MCP, or GitHub issues via `gh` with labels as the state machine.

## Skills

| Skill | Role |
| --- | --- |
| [fleet-planner](./fleet-planner/SKILL.md) | Turn a batch of tracker tickets (Linear or GitHub issues) into implementation-ready PRDs via parallel planning agents. |
| [fleet-researcher](./fleet-researcher/SKILL.md) | One planning subagent: a single code-grounded audit, PRD draft, or adversarial verification assignment. |
| [fleet-dispatch](./fleet-dispatch/SKILL.md) | Orchestrate several independent tickets in parallel, one agent per herdr worktree, each producing its own PR. |
| [fleet-task](./fleet-task/SKILL.md) | One implementation subagent: a single ticket end to end in a dedicated worktree, delivered as one PR. |
| [fleet-review](./fleet-review/SKILL.md) | Review every PR a fleet run produced in one pass, including cross-PR checks (merge order, ownership boundaries, duplication). |

## Installation

`~/.claude/skills/fleet-*` are symlinks into this repo, so editing here updates Claude Code immediately. OpenCode does not follow symlinks in its skills directory — install real copies there and re-sync after edits:

```sh
for s in fleet-dispatch fleet-planner fleet-researcher fleet-review fleet-task; do
  ln -sfn ~/Documents/code/fleet-skills/$s ~/.claude/skills/$s
  rm -rf ~/.config/opencode/skills/$s
  cp -R ~/Documents/code/fleet-skills/$s ~/.config/opencode/skills/$s
done
```
