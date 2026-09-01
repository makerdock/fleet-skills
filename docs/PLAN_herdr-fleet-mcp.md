# Fleet MCP + herdr hooks

Plan for an MCP server that replaces direct `herdr` CLI use by fleet agents, owns the
orchestrator→pane map, and gets woken by herdr's own hook system when a pane finishes.

Derived from a hands-on probe against live **herdr 0.8.0** on 2026-08-31: socket API
schema dump, a real `events.subscribe` stream, and a throwaway plugin (`local.fleet-probe`)
linked and unlinked to enumerate the hook surface. Everything in §1 was executed, not
inferred.

---

## 1. Verified by probe

| # | Claim | Evidence |
|---|---|---|
| V1 | **herdr has a native plugin hook system** | `[[events]] on = "pane.agent_status_changed"` in `herdr-plugin.toml`; herdr spawns the command per event |
| V2 | **Exactly 22 event names are valid hooks** | Linked a probe with 32 candidates; herdr returned `warnings: ["unknown event '<x>'"]` for 10. Full list in §2 |
| V3 | **`pane.output_matched` is NOT a plugin hook** | Rejected as unknown, though it *is* a valid socket subscription. Content triggers need the socket, not a hook |
| V4 | Hooks get event + context + durable dirs | `HERDR_PLUGIN_EVENT`, `_EVENT_JSON`, `_CONTEXT_JSON`, `_ID`, `_ROOT`, `_CONFIG_DIR`, `_STATE_DIR`, `_ENTRYPOINT_ID`, `_ACTION_ID`, `_CLICKED_URL`, `_LINK_HANDLER_ID` |
| V5 | The event stream is real and live | Captured `{"event":"pane.agent_status_changed","data":{"agent":"claude","agent_status":"blocked","pane_id":"w4E:pD","workspace_id":"w4E"}}` the instant this pane raised a question prompt |
| V6 | `events.subscribe` needs a **dedicated** connection | Sending `agent.list` on a subscribed connection made the server drop it. Reproducible |
| V7 | `pane.agent_status_changed` is **per-pane** on the socket | `{"type":"pane.agent_status_changed"}` without `pane_id` → connection dropped. Global as a *plugin hook*, pane-scoped as a *subscription* |
| V8 | **Pane ↔ agent session identity is exact** | `herdr agent get w4E:pD` → `agent_session.value = 6a2a0ee5-74fd-4752-8123-ab08f83876f3`, matching this session's own id |
| V9 | The Claude transcript is on disk and readable | `~/.claude/projects/-Users-utkarsh-Documents-code-fleet-skills/6a2a0ee5-….jsonl`, 610 KB, live |
| V10 | Plugin runs are audited by herdr | `herdr plugin log list` returns per-invocation `event`, `command`, `exit_code`, `stderr`, `started/finished_unix_ms` |
| V11 | Prior art exists on this machine | `local.hermes-acpx-orchestrator` already hooks `pane.agent_status_changed` → `node handoff.mjs` and relays to a pane. `cobanov.herdr-ntfysh` does the same for ntfy |

**V2 + V3 is the headline.** The hook layer is a *lifecycle* bus, not a *content* bus.
It tells you a pane changed state; it can never tell you a pane printed a particular line.
That single fact decides the architecture below.

## 2. The hook surface, exactly

Accepted as `[[events]] on = …` (22):

```
pane.created   pane.closed    pane.exited   pane.focused   pane.moved
pane.agent_detected            pane.agent_status_changed
tab.created    tab.closed     tab.focused   tab.moved      tab.renamed
workspace.created  workspace.closed  workspace.focused
workspace.moved    workspace.renamed workspace.reordered  workspace.updated
worktree.created   worktree.opened   worktree.removed
```

Rejected (valid socket subscriptions, **not** hooks): `pane.output_matched`,
`pane.scroll_changed`, `pane.updated`, `workspace.metadata_updated`, `layout.updated`.

Payload shape, captured live:

```jsonc
// $HERDR_PLUGIN_EVENT       => "pane.created"        (dotted)
// $HERDR_PLUGIN_EVENT_JSON  => event name is SNAKE_CASE inside the payload
{"event":"pane_created","data":{"type":"pane_created","pane":{"pane_id":"w4E:pE", …}}}

// $HERDR_PLUGIN_CONTEXT_JSON — the UI's view, NOT the event's subject
{"workspace_id":"w4E","workspace_label":"fleet-skills","tab_id":"w4E:t2",
 "tab_label":"mcp","focused_pane_id":"w4E:pD","focused_pane_agent":"claude",
 "focused_pane_status":"working","invocation_source":"api","correlation_id":"tab.focused"}
```

Three traps, all confirmed:

- **The manifest name is dotted, the payload name is snake_case.** Match on
  `HERDR_PLUGIN_EVENT`, not on `payload.event`.
- **`context.focused_pane_id` is the UI's focused pane, not the event's pane.** Follow
  `event.data.pane_id` only. (The hermes plugin's README states this as a guarantee — it
  learned it the hard way.)
- **The status payload carries no session identity.** `agent_status_changed` gives
  `pane_id`, `workspace_id`, `agent`, `agent_status` — nothing else. Resolving *which
  dispatch this is* requires a follow-up `herdr agent get <pane_id>` (V8).

## 3. The hooks question: three layers, not two

| | L1 — herdr plugin hooks | L2 — herdr integration hooks | L3 — harness hooks |
|---|---|---|---|
| What | `[[events]]` in `herdr-plugin.toml` | `herdr integration install claude` | `~/.claude/settings.json` `hooks` |
| Who owns it | us | **herdr** | us |
| Fires on | 22 lifecycle events (§2) | harness session events | SessionStart, Stop, SubagentStop, PreCompact, SessionEnd, PreToolUse… |
| Sees | pane/tab/ws/worktree ids, agent status | `session_id`, `transcript_path` | full hook payload incl. cwd + transcript |
| Works for | **every agent kind** — claude, codex, opencode, droid | 16 harnesses, one script each | Claude Code only |
| Lifecycle | herdr server starts/stops it | herdr overwrites on update | ours |

**L2 is not ours to touch.** The installed script says so in its own header:

```
# managed by herdr; reinstalling or updating the integration overwrites this file.
# add custom hooks beside this file instead of editing it.
```

It exists solely to push `agent_session_id` + `agent_session_path` into herdr — which is
what makes V8 work. We consume its output; we never edit it.

### Verdict

**L1 is the backbone. L3 is an optional precision upgrade. Neither alone is sufficient,
and "orchestrator-only hooks" is the one option that cannot work at all.**

- **L1 alone gets you 90%.** It is the only layer that is harness-agnostic, which the
  repo's stated invariant requires ("This holds on every harness — Claude Code, OpenCode,
  Herdr panes, Daytona sandboxes"). It fires whether the subagent reports, forgets,
  crashes, or runs out of context — the exact failure it exists to catch. Its weakness is
  semantic: it knows *the pane stopped*, never *the ticket succeeded*.
- **Orchestrator-level hooks cannot detect subagent completion.** An orchestrator's
  `Stop`/`SessionStart` hooks fire on the orchestrator's own turns. They are useful for
  *map durability* — `SessionStart` registers the run, `PreCompact` persists the map before
  it is summarised away, `SessionEnd` marks the run abandoned — and useless for the thing
  you actually asked for. Necessary, not sufficient.
- **Agent-level (L3) hooks buy precision, not capability.** A `Stop` hook in the
  dispatched agent's settings is authoritative about turn end and carries `session_id` +
  `transcript_path`. But it fires on *every* turn end, needs per-worktree settings
  injection, and breaks the harness-agnostic invariant. Add it later as an accelerator for
  Claude Code panes; never make it a dependency.

So: **L1 for the universal safety net, L3 optional per-harness, orchestrator hooks only for
surviving compaction.** And because of V3, the *semantic* signal — PR URL, test results,
blockers — cannot come from any hook. It has to come from the agent calling an MCP tool.

## 4. Architecture

```
┌─ orchestrator pane ──────────┐        ┌─ subagent pane (per worktree) ─┐
│  claude + fleet-dispatch     │        │  claude + fleet-task           │
│  └── MCP: fleet_* tools ─────┼───┐    │  └── MCP: fleet_* tools ───┐   │
└──────────────────────────────┘   │    └────────────────────────────┼───┘
                                   ▼                                 ▼
                        ┌───────────────────────────────────────────────┐
                        │  registry  (SQLite, WAL)                      │
                        │  $HERDR_PLUGIN_STATE_DIR/fleet.db             │
                        │  runs · dispatches · messages · events        │
                        └───────────────────────────────────────────────┘
                                   ▲                          │
                                   │ writes                   │ nudge
┌─ herdr server ────────────────┐  │                          ▼
│  [[events]]                   │  │            herdr agent prompt <orch-pane>
│   pane.agent_status_changed ──┼──┴─> fleet-hook (spawned per event, exits 0)
│   pane.exited / pane.closed   │
│   worktree.removed            │
└───────────────────────────────┘
```

Three artifacts, one binary:

1. **`fleet-mcp` (stdio MCP server)** — one per agent session, launched by the harness.
   Typed tools over herdr + the registry.
2. **`fleet-hook` (plugin entrypoint)** — spawned by herdr per event, exits in
   milliseconds, exits `0` always.
3. **`fleet.db`** — the map, in `$HERDR_PLUGIN_STATE_DIR`, shared by both.

**The critical constraint that forces this shape:** an MCP server *cannot wake an idle
Claude Code session.* MCP has server→client notifications, but the harness does not turn
one into a new turn. The only thing that wakes an idle pane is text arriving in its input —
i.e. `herdr agent prompt`. So the nudge path must live outside the MCP process, in
something herdr keeps alive. That is what the plugin hook is for.

### Why a plugin, not a daemon

herdr owns the process lifecycle, restarts it with the server, gives it durable config and
state dirs, and — per V10 — logs every invocation with exit code and stderr. A daemon
would mean owning start/stop/crash-recovery and a dedicated socket connection (V6) for a
job herdr already does. The one thing a plugin cannot do is *time-based* work: stall
detection and nudge retry have no event to hang off. Handle that by having `fleet_status`
sweep on read, and only add a timer if that proves insufficient.

## 5. The map

```sql
runs(run_id, orchestrator_pane_id, orchestrator_session_id, orchestrator_kind,
     repo, base_sha, label, status, started_at, ended_at)

dispatches(dispatch_id, run_id, ticket, wave,
           pane_id, workspace_id, tab_id, agent_name, agent_kind,
           agent_session_id, transcript_path, worktree_path, branch, report_path,
           status,            -- launched|working|blocked|done|reported|abandoned
           last_status, last_status_at, terminal_at,
           nudge_state,       -- none|pending|sent|suppressed
           nudge_attempts, pr_url, summary)

messages(msg_id, dispatch_id, direction, kind, body, delivered, state_change_seq, at)
events(event_id, pane_id, event, payload, at)   -- append-only audit
```

Two rules that keep it honest:

- **Key on `agent_session_id`, not `pane_id`.** herdr's own skill warns that a pane moved
  between workspaces gets a *new* workspace-qualified id, and closed ids are never reused.
  `pane_id` is a mutable pointer; the session UUID (V8) is the identity.
- **`events` is append-only.** When an orchestrator asks "what happened while I was
  compacting", it reads the log, not a reconstruction.

## 6. Tool surface

Fleet-shaped, not a mirror of herdr's 90 socket methods.

**Orchestrator — dispatch and map**
- `fleet_run_start` / `fleet_run_end` — open a run, bind this pane as orchestrator.
- `fleet_dispatch(ticket, branch, prompt, wave)` — worktree create + pane + agent start +
  register + subscribe, in one call. Returns `dispatch_id`, `pane_id`, worktree path.
  Replaces ~6 fragile CLI calls, each with its own quiet-failure mode.
- `fleet_status()` — the map: every dispatch, registry state joined with live
  `herdr agent list`, waves, what's been nudged, what's gone quiet. **This is the
  post-compaction recovery call.**
- `fleet_cleanup(dispatch_id)` — worktree removal with the dirty-check built in; refuses
  on uncommitted work or commits not on base.

**Reading a subagent — three tiers, in order of reliability**
- `fleet_transcript(dispatch_id, {last_n, role, grep})` — parse the subagent's Claude
  transcript JSONL (V9) by session id. Complete, structured, survives the alternate
  screen. **This is the good one.**
- `fleet_artifact(dispatch_id)` — the durable report file the agent writes.
- `fleet_pane_read(dispatch_id, lines)` — `herdr pane read --source recent-unwrapped`.
  Last resort: herdr's own skill documents that Claude Code renders on the alternate
  screen, so rows that scroll off *cannot* be recovered at any `--lines` value.

**Messaging — bidirectional, address-by-meaning**
- `fleet_send(to, text)` — `to` accepts a dispatch id, ticket key, agent name, pane id, or
  the literal `"orchestrator"`. Resolves through the registry, sends via `herdr agent
  prompt`, then **verifies delivery** by re-reading `state_change_seq` and returns
  `delivered: true|false`. This closes the single worst failure in the current skills:
  `herdr agent send` does not exist, fails silently, and the agent then writes "reported to
  the orchestrator" on the strength of its own echo.
- `fleet_report(status, summary, pr_url?, blockers?)` — the subagent's structured
  "message the orchestrator". It does not need to know the orchestrator's pane id; the
  registry does. Marks the dispatch `reported`, suppresses the hook's fallback nudge, and
  delivers a payload a status change never could.
- `fleet_inbox()` — drain completion/blocker events since last read. For when the
  orchestrator wakes for any reason and wants to know what it missed.

**Self-destruct**
- `fleet_finish({status, summary, pr_url})` — the guarded teardown, in order:
  1. `fleet_report` the result;
  2. **wait for orchestrator ack** (the existing `fleet-researcher` contract already
     requires an acknowledged handoff before a subagent closes its own pane);
  3. refuse if the worktree is dirty or holds commits not on base — a self-destruct that
     discards work is the one unrecoverable bug in this design;
  4. `herdr pane release-agent`, then `herdr pane close $HERDR_PANE_ID`.
- `fleet_abandon(reason)` — the escape hatch: mark abandoned, nudge the orchestrator with
  the reason, leave the worktree and pane alone for a human.

## 7. Nudge policy

**Fallback-only.** The self-report is the nudge; the hook fires only when no report
arrived.

```
pane.agent_status_changed → done|idle
  └─ resolve dispatch by pane_id → agent_session_id
     ├─ dispatch already `reported`   → suppress, record, exit 0
     ├─ status not settled for N sec  → arm pending, exit 0
     └─ else                          → nudge orchestrator, mark sent
```

Six hazards, five of them already proven by the two plugins on this machine:

1. **`done` is not the only completion.** ntfysh's ARCHITECTURE.md: herdr *usually* emits
   `done`, but some completions arrive only as `working → idle`. Persist last-seen status
   per pane and treat both as terminal.
2. **Replying to a pane re-triggers the hook.** The reply makes the pane go `working` then
   `done` again → another hook → another reply. hermes guards this with a 5-minute
   self-reply TTL file. Ours keys the guard on `dispatch_id`, not pane+status.
3. **`unknown` is not completion.** herdr's own skill says so explicitly. Never nudge on it.
4. **Never prompt a `blocked` orchestrator.** Text sent to a pane showing an approval
   dialog can be consumed as the answer to that dialog. Check status first; hold the nudge.
5. **Coalesce.** Five agents finishing while the orchestrator is mid-turn must produce one
   queued message, not five.
6. **A dead orchestrator gets a notification, not a nudge.** If its pane is gone, mark the
   run orphaned and `herdr notification show` to the human.

And the invariant for the handler itself: **exit 0, always.** ntfysh's stated rule —
"the event path never fails loudly" — because a handler that exits non-zero on every event
can disrupt herdr's event pipeline. Diagnostics go to stderr, which V10 captures.

## 8. Open decisions

| # | Decision | Recommendation |
|---|---|---|
| D1 | Language | **One Go binary** — `fleet-mcp` / `fleet-hook` subcommands. herdr respawns the handler on *every* status change, so cold start is a real cost; ntfysh chose Go over Node for exactly this. Single artifact, no `node_modules` for herdr to build |
| D2 | Repo | Its own repo (`herdr-fleet-mcp`), installed with `herdr plugin link`. It is a binary with tests, not a skill; `fleet-skills` stays markdown |
| D3 | L3 hooks now or later | **Later.** Ship L1; add opt-in Claude `Stop` hooks once the fallback path has proven itself |
| D4 | Stall detection | Sweep-on-read in `fleet_status` first; add a timer only if that misses |

## 9. Build order

1. **Registry + `fleet_status` + `fleet_send`** — the map and verified delivery. Ships the
   two highest-value fixes (post-compaction recovery, no more phantom "sent") with no hook
   involved. Testable against a fleet launched entirely by hand.
2. **`fleet-hook` plugin** — status hook, dedup, self-reply guard, fallback nudge. Test
   with `HERDR_PLUGIN_EVENT_JSON=… ./fleet-hook` before linking anything, exactly as the
   hermes plugin does.
3. **`fleet_dispatch` + `fleet_report` + `fleet_inbox`** — the happy path; the hook drops
   to true fallback.
4. **`fleet_transcript` / `fleet_artifact` / `fleet_pane_read`** — subagent reading.
5. **`fleet_finish` / `fleet_abandon` / `fleet_cleanup`** — guarded teardown.
6. **Rewrite the skills against the tools.** `fleet-dispatch` and `fleet-task` currently
   spend hundreds of lines warning about CLI surface drift, `herdr agent send` not
   existing, and echoes that look like confirmations. Typed tools delete that prose
   outright — which is the real payoff.
