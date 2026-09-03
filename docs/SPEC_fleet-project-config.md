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

A role may also declare a **fallback** recipe with `<role>.fallback.kind`,
`<role>.fallback.model`, and `<role>.fallback.flags`. It is a second complete recipe for
the same role, used only under the narrow conditions in *Declared fallback* below.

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
with the resolved recipe fails and the role declares no fallback, **STOP and tell the
user which key is wrong and what the valid values are.** Never quietly fall back to the
built-in default: a fleet that silently runs on a different engine than the repo asked
for is the exact failure this file exists to prevent, and silent fallback also defeats
the whole point of pinning.

## Declared fallback

`<role>.fallback.*` is the one sanctioned way for a role to change engine mid-run, and it
is not a contradiction of the rule above: the fallback is *pinned in the same file*, so
the user has already seen and approved it. The prohibition is on switching to an engine
nobody declared — not on honouring a second choice the repo wrote down.

Take the fallback only when the primary recipe cannot run:

- the primary CLI or model refuses to start (unrecognized flag, unknown model id, the TUI
  dies immediately), or
- the primary provider is unusable for this run — out of credits, rate-limited, expired
  or revoked key, provider outage.

Never take it because the primary produced **bad work**. A weak diff, a failed test, a
misread ticket — those are judgment calls for a human, and silently re-running the ticket
on a different model buries the signal that the pinned model is the wrong choice. Retry
or escalate to the user instead.

Announce every switch, loudly, in the run's own transcript and in the report the
orchestrator gives the user:

```
Agent recipe: task = opencode / zai-coding-plan/glm-5.3-flash --auto   (from .fleet)
  !! primary unavailable (provider returned: out of credits)
  -> fell back to claude / opus --dangerously-skip-permissions   (from .fleet task.fallback.*)
```

A fallback that is taken but not reported is a silent fallback, and is forbidden by the
section above. If the fallback ALSO fails, stop — do not walk to the built-in default.
One declared fallback per role; there is no chain.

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
task.model = zai-coding-plan/glm-5.3-flash
task.flags = --auto

# If the Z.AI plan is out of credits or the TUI will not boot, fall back to Opus
# rather than stalling the wave. Taken only on unavailability, never on bad output.
task.fallback.kind  = claude
task.fallback.model = opus
task.fallback.flags = --dangerously-skip-permissions
```

On this repo, with no `.fleet.local` and no instruction override, a dispatch launches
execution agents as `opencode -m zai-coding-plan/glm-5.3-flash --auto`, and a planning run
launches its subagents as `claude --model fable --dangerously-skip-permissions`. If the
Z.AI plan is out of credits that day, the wave launches as
`claude --model opus --dangerously-skip-permissions` instead and says so; if GLM merely
writes a poor diff, it does not. A role with no key of its own and no `default.*` simply
uses the built-in default.
