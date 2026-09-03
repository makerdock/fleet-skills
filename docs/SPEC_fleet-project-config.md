# SPEC: `.fleet` — the per-repo fleet agent recipe

A `.fleet` file at the root of the TARGET repo — the repo the fleet operates on, e.g.
`capacitr-app/.fleet`, never fleet-skills itself — pins which harness and model the fleet's
agents run on, per role, so the preference survives across dispatches. Without it, a user
who wants a different engine must re-state the override in natural language on EVERY
dispatch; with it, one committed file answers the question for the whole team.

This is the normative spec. The orchestrator skills (`fleet-dispatch`, `fleet-planner`)
link here instead of restating the rules; where a skill and this file disagree, this file
wins. Nothing about `.fleet` gets installed by `install-fleet` — it is read from the
target repo at run time.

## Format

Plain text. One `key = value` per line. `#` starts a comment. Blank lines are ignored.
Keys are case-insensitive; whitespace around `=` is insignificant.

Deliberately not JSON/YAML/TOML: the file must stay hand-editable and diff-friendly, and
the skills read it with `grep`/`sed`, not a parser. Never build a parser for it. One line
of shell answers any lookup:

```sh
grep -i '^[[:space:]]*task\.model' .fleet | head -n1 | sed 's/^[^=]*=[[:space:]]*//'
```

## Keys

`<role>.kind`, `<role>.model`, `<role>.flags` for each role:

| role | what it launches |
|---|---|
| `planner` | fleet-planner's research/draft/verify subagents (fleet-researcher) |
| `task` | fleet-dispatch's execution agents (fleet-task) |
| `review` | fleet-review agents |
| `deploy` | fleet-deploy agents |
| `default` | fallback for any role not given its own key |

- `kind` is a `herdr agent --kind` value (`claude`, `opencode`, `codex`, …).
- `model` is passed to that CLI's model flag.
- `flags` is appended verbatim to the launch argv.

**`flags` is where the unattended flag lives.** A `.fleet` that sets `kind` MUST also
carry the right unattended flag for that CLI — `--dangerously-skip-permissions` for
`claude`, `--auto` for `opencode`, that CLI's auto-approve equivalent elsewhere — or the
fleet will hang waiting on a permission prompt no human is watching.

## Resolution order

Highest wins:

1. An explicit instruction in the user's invocation for THIS run (e.g. `/fleet-dispatch
   but use opencode glm`). A live human override always wins.
2. `.fleet.local` → `<role>.*`, then its `default.*` — personal per-machine overrides,
   same format, same keys. Instruct users to gitignore it.
3. `.fleet` → `<role>.*`
4. `.fleet` → `default.*`
5. The built-in default: mirror the orchestrating session's harness and model, per
   fleet-planner's Tooling recipe table.

`.fleet` itself is COMMITTED, so a team shares one recipe; `.fleet.local` is the one
file in the scheme that never gets committed.

## Failure mode — no silent fallback

If `.fleet` names a `kind` that `herdr agent`'s kind list does not have, or the launch
with the resolved recipe fails, **STOP and tell the user which key is wrong and what the
valid values are.** Never quietly fall back to the built-in default: a fleet that
silently runs on a different engine than the repo asked for is the exact failure this
file exists to prevent, and silent fallback also defeats the whole point of pinning.

## Visibility

Every orchestrator skill that resolves a recipe must ECHO the resolved recipe, and where
each part came from, in its pre-launch enumeration — the same block that already lists
repository/external writes. One line per role is enough:

```
Agent recipe: task = opencode / zai-coding-plan/glm-5.3 --auto   (from .fleet)
              planner = claude / fable --dangerously-skip-permissions   (built-in default)
```

The user must be able to see, before approving, which engine is about to run.

## Worked example

The real capacitr-app setup — planning stays on Claude Fable while execution runs
OpenCode GLM via the Z.AI coding plan:

```
# .fleet — fleet agent recipe for this repo
# Planning stays on Claude Fable; execution runs OpenCode GLM via the Z.AI coding plan.

planner.kind  = claude
planner.model = fable
planner.flags = --dangerously-skip-permissions

task.kind  = opencode
task.model = zai-coding-plan/glm-5.3
task.flags = --auto
```

On this repo, with no `.fleet.local` and no instruction override, a dispatch launches
execution agents as `opencode -m zai-coding-plan/glm-5.3 --auto`, and a planning run
launches its subagents as `claude --model fable --dangerously-skip-permissions`. A role
with no key of its own and no `default.*` simply uses the built-in default.
