# Fleet v2 — Daytona sandboxes

Plan for running `fleet-researcher` and `fleet-task` inside Daytona cloud sandboxes while
keeping the herdr experience identical to today's local-worktree fleet.

Derived from a hands-on spike against the live Daytona API on 2026-08-19 (sandboxes
`fleet-spike-01`, `fleet-net-test`, `fleet-warm-test`, `fleet-ctrl` — all destroyed).
Everything in "Verified" below was executed, not inferred.

---

## 1. Verified by spike

| # | Claim | Evidence |
|---|---|---|
| V1 | Daytona has first-class, revocable, expiring SSH | `POST /api/sandbox/{id}/ssh-access` → `ssh <token>@ssh.app.daytona.io`; `DELETE` revokes |
| V2 | SSH auth needs no keypair | The 32-char token *is* the username. Nothing to distribute or rotate on the host |
| V3 | Cold start is 2–5 s | `daytona-small` 2 s; 4 CPU/8 GB from a custom snapshot 5 s |
| V4 | A remote process renders live in a herdr pane | `herdr pane split` + `herdr pane run <pane> "<launcher> 'exec opencode'"` streamed remote stdout into the pane |
| V5 | **herdr 0.8.0 ships an explicit agent-state push API** | `herdr pane report-agent <pane> --source fleet-sbx --agent opencode --state working` → pane reported `agent=opencode status=working` |
| V6 | A pushed agent is a *fully addressable* herdr agent | It appeared in `herdr agent list`; `herdr agent get/rename` worked; renamed to `sbx-researcher-01` and targetable by name |
| V7 | Tier 1 egress reaches everything we need | Fresh sandbox: `api.github.com` 200, `registry.npmjs.org` 200, `api.anthropic.com` 404 (reachable), `api.deepseek.com` 401 (reachable) |
| V8 | The fine-grained PAT is present and correct-shaped | `.env` holds `SUBAGENT_GITHUB_PAT` (`github_pat_…`), gitignored and untracked |

**V5 is the headline.** Last session's design assumed we'd be at the mercy of herdr's
screen-scrape detector recognising a TUI over SSH. We don't have to be — state can be
pushed deterministically. That removes the single largest risk from the v2 design.

## 2. Blockers and constraints found

| # | Finding | Impact |
|---|---|---|
| B1 | **Tier 1 caps total memory at 10 GiB** (docs claim 20) | At 4 CPU/8 GB per agent you can run **exactly one** agent. A 6-agent fleet needs 48 GiB → Tier 2 |
| B2 | **Custom snapshots lose egress on Tier 1** | Child of `fleet-base-v1`: opencode + secrets intact, `api.github.com` RESET. Control from the official snapshot at the same moment: 200. Reproducible |
| B3 | **Snapshotting a running sandbox permanently kills its egress** | `fleet-spike-01` never recovered after `POST /snapshot` |
| B4 | Network *customisation* is Tier 3+ ($500 top-up) | `networkAllowList` / `domainAllowList` / `networkBlockAll` are silently ignored on Tier 1–2 |
| B5 | **Secrets baked into a snapshot persist into every child** | `~/.fleet-env` survived into the child sandbox verbatim |
| B6 | The `slackr` API key cannot delete snapshots | Permissions are `write:sandboxes`, `delete:sandboxes` only → `DELETE /snapshots/{id}` returns 403 |

### Immediate action required

Snapshot **`fleet-base-v1`** (id `bafe3544-9d2e-4705-b894-a432797fe2f0`, 14.17 GB) still
exists and **contains the live `SUBAGENT_GITHUB_PAT` and `DEEPSEEK_API_KEY` in
`~/.fleet-env`**. I could not delete it (B6). Delete it from the dashboard, and rotate
both credentials — anyone who can launch from that snapshot gets both keys.

This is B5 demonstrated on our own first attempt, which is exactly why the build phase
below writes secrets **after** the snapshot is taken, never before.

## 3. Tier decision

Tier 1 permits one agent (B1), which defeats the purpose. Tier 2 is a **$25 top-up**
and lifts the cap to 100 vCPU / 200 GiB — comfortably 6 concurrent 4×8 agents.

Tier 3 costs $500 and buys only: custom-snapshot egress (B2) and network customisation
(B4). Neither is needed for v1 of this. **Go to Tier 2, stay there.**

### Snapshotting is deferred (decided)

Snapshots are **out of scope for v2**. Three independent reasons agree:

1. They don't work at our tier — a custom snapshot's children have no egress (B2).
2. They're actively dangerous until §9's rules are in place — the first one we took
   leaked both credentials into a 14 GB image we then couldn't delete (B5, B6).
3. They buy very little. Boot is 2 s; the only thing a snapshot saves is ~40 s of
   `npm i -g`, against a 90-minute agent run — under 1% of wall-clock.

So: **install dependencies at boot.** Total ready-time ≈45 s. Revisit only if Phase 4
shows install time actually hurting, and then evaluate **volumes** (open question 2)
before paying $500 for Tier 3 — volumes may give dependency caching without the tier jump.

## 4. Cost

Published rates: **$0.0504 /vCPU-hr**, **$0.0162 /GiB-RAM-hr**, **$0.000108 /GiB-hr**
storage (first 5 GB free). Billed per second for the whole time the sandbox is alive —
not just active CPU.

A 4 vCPU / 8 GiB agent:

```
4 × 0.0504  = $0.2016 /hr
8 × 0.0162  = $0.1296 /hr
10 GB disk  = $0.0011 /hr
              ---------
              $0.332  /hr
```

| Scenario | Cost |
|---|---|
| One agent, 1.5 h | $0.50 |
| Batch of 6 agents × 1.5 h | **$2.99** |
| 20 batches/month | $60 |
| $200 free credit covers | ~67 batches |

**Snapshot storage**, for the record since it's deferred: 14.17 GB × $0.000108 × 730 h ≈
**$1.12/month** per snapshot. So the answer to "would snapshots cost us" is *yes, about a
dollar a month each* — i.e. cost was never the reason to skip them. They're deferred
because they break egress and leak secrets, not because of the bill.

The dominant cost is model tokens, not sandbox compute. Do not optimise the sandbox bill.

## 5. Architecture

The substitution is deliberately narrow. `fleet-dispatch` today calls
`herdr worktree create`; v2 calls "provision sandbox + open SSH pane". Pane IDs, the
HANDOFF handshake, report files and the stage-label lifecycle are unchanged, because the
pane is still a local herdr pane.

Two things downstream *do* change, and both are covered below: agent state must be
**pushed** rather than autodetected (§5.3), and `herdr agent prompt` does **not** work
against a sandbox pane (§5.2) — drive those with `pane run` + `send-keys`.

```
LOCAL (herdr)                                    DAYTONA (us-region container)
┌───────────────────────────┐
│ orchestrator pane w4E:p2  │
│  fleet-dispatch / planner │
└─────────┬─────────────────┘
          │ 1. POST /sandbox  (2 s)
          │ 2. POST /ssh-access → token
          │ 3. write launcher script
          │ 4. pane split --no-focus
          │ 5. pane run "<launcher> 'exec claude …'"
          ▼
┌───────────────────────────┐   ssh -t    ┌────────────────────────────┐
│ pane w4E:p5               │◄───────────►│ agent TUI (claude/opencode)│
│ "sbx-researcher-01"       │   PTY       │ repo clone + skills        │
│ user SEES the live TUI    │             │ ~/.fleet-env (0600)        │
└─────────┬─────────────────┘             └────────────────────────────┘
          │
          │ 6. pane report-agent  ← state pushed, not scraped
          ▼
   herdr agent list / wait / prompt  — indistinguishable from a local agent
```

### 5.1 The communication channel (the core question)

**Signal over the screen; data over SSH.** No reverse tunnel, no relay service, no
exposed port. Validated end-to-end in the live demo (§12).

- **remote → local (signal)**: the sandbox agent prints a bare marker line —
  `@@FLEET HANDOFF_READY <nonce>@@`. A detached local watcher is **blocked** on
  `herdr pane wait-output <pane> --regex "@@FLEET (HANDOFF_READY|BLOCKED) <nonce>"` and
  returns the instant it appears.
- **remote → local (data)**: the watcher then reads structured output **over SSH from a
  convention path**, `/home/daytona/work/artifacts/<TICKET>.json`. It never parses data
  off the screen.
- **local → remote**: `herdr pane run <pane> "<text>"` followed by
  `herdr pane send-keys <pane> enter`.

> **Do not put data in the marker.** The first draft of this design carried the artifact
> path in the marker itself. It broke immediately: the TUI wrapped and padded the line, so
> `/home/daytona/work/artifacts/demo.json` was scraped back as
> `/home/daytona/work/     artifacts/demo.json`. The screen is a rendered viewport, not a
> stream — treat it as a doorbell, never as a payload. Keep markers short enough that they
> cannot wrap.

`fleet-researcher`'s two-turn handshake survives, with one substitution: the subagent
emits a marker to stdout instead of calling `herdr agent prompt` itself (it has no herdr
binary and no socket access).

**Who actually notifies the orchestrator.** The sandboxed agent never reaches the parent —
it only writes to its own terminal. The push is performed by
`~/.fleet/watch-sandbox.sh`, one detached process per sandbox, which blocks on
`wait-output` and then calls `herdr agent prompt <parent>` — which types into the parent's
Claude session and wakes it. This is what keeps the design compliant with
fleet-dispatch's **"Never poll agents for progress"** rule: the orchestrator still receives
a genuine push and stays yielded; the waiting happens in a shell process that costs no
tokens. Skip the watcher and the orchestrator has to watch the pane itself, which is
precisely the banned pattern.

> **The nonce is load-bearing.** `wait-output` scans *existing* scrollback before it waits.
> A bare marker left over from an earlier run in the same pane matches instantly and
> reports a handoff that never happened — observed in testing, returning in 0 s. Mint a
> unique nonce per run **in the launcher**, not in the agent, and match on it.

The watcher maps markers to pushed state:

| Marker | Local action |
|---|---|
| `@@FLEET STATE=working@@` | `herdr pane report-agent … --state working` |
| `@@FLEET STATE=blocked@@` | `… --state blocked --message …` |
| `@@FLEET HANDOFF_READY …@@` | `report-agent --state idle`, fetch artifact, prompt parent |

### 5.2 Two control-path constraints (both hit in the demo)

**`herdr agent prompt` does NOT work against a sandbox pane.** It returns
`agent_not_ready: agent … is no longer the pane foreground process` — herdr validates the
reported agent against the pane's actual foreground process, which is `ssh`, not the agent.
So `report-agent` buys **visibility and addressing** (`agent list`, `agent get`,
`agent rename`, and correct status in the sidebar) but **not** the `agent prompt` path.
Drive sandbox agents with `pane run` + `pane send-keys` instead.

**Bracketed paste swallows the Enter.** `pane run` sends text and Enter together, but a
TUI in bracketed-paste mode absorbs the newline into the paste — the text lands in the
composer and just sits there. Always follow with an explicit
`herdr pane send-keys <pane> enter`.

### 5.3 Why not the alternatives

- *Reverse SSH tunnel to the herdr socket* — the socket is local-only and
  `ssh -R` Unix-socket forwarding needs `StreamLocalBindUnlink yes` on the **remote**
  sshd, which we don't control on Daytona's gateway. Untested and probably unavailable.
- *Daytona preview URLs* — would expose an inbound port publicly. Unnecessary attack
  surface for a callback we can get for free.
- *Relying on herdr's native detector* — **tested, and it does not fire.** A fully
  rendered opencode TUI running over SSH stayed `agent: None, status: unknown` for its
  entire lifetime. `report-agent` is therefore **load-bearing, not a fallback**: without
  it a sandbox pane is invisible to `herdr agent list` and to every `fleet-dispatch`
  monitoring call.

## 6. Sandbox lifecycle

Split Codex-style into a cached build phase and a per-ticket phase.

**Phase A — provision (per ticket, ~45 s)**
1. `POST /api/sandbox` — `snapshot: daytona-large`, `autoStopInterval: 15`,
   `autoDeleteInterval: 180`, `ttlMinutes: 240`, `labels: {fleet: <batch>, ticket: CAP-411}`.
   **Always set the auto-* guards** — they are the only thing standing between a crashed
   orchestrator and a sandbox billing all weekend.
2. `POST /api/sandbox/{id}/ssh-access` with `expiresInMinutes` matched to the run.
3. Write `~/.fleet/sessions/<name>.sh` locally (see §7).
4. Install the agent CLI: `npm i -g @anthropic-ai/claude-code` (or `opencode-ai`).
5. Push secrets **over stdin, never argv** — argv is visible in remote `ps`:
   ```sh
   printf '%s\n' "export GITHUB_TOKEN=…" | launcher 'umask 077; cat > ~/.fleet-env'
   ```
6. Deliver skills (§8).
7. `git clone` the repo with the PAT, cut the branch from `origin/main`.

**Phase B — run**
8. `herdr pane split --current --direction right --no-focus` → parse `result.pane.pane_id`.
9. `herdr pane rename <pane> "sbx:<ticket>"`.
10. **Connect the shell first, then start the agent inside it — two steps, not one:**
    ```sh
    herdr pane run <pane> "<launcher>"                       # interactive remote shell
    herdr pane run <pane> ". ~/.fleet-env && cd /work/repo && opencode"
    ```
    Passing the agent as the SSH command (`<launcher> 'exec opencode'`) **wedged the pane**
    in testing: the TUI never painted, and ctrl-c could not recover it — the pane had to be
    destroyed. Connecting first is the difference between a working demo and a dead pane.
11. `herdr pane report-agent <pane> --source fleet-sbx --agent opencode --state working`.
12. `herdr agent rename <pane> "sbx-<ticket>"` → addressable by name thereafter.
13. Start the watcher, detached, with a freshly minted nonce:
    ```sh
    NONCE=$(openssl rand -hex 4)
    nohup ~/.fleet/watch-sandbox.sh <sbx-pane> <parent-pane> sbx-<ticket> \
      ~/work/artifacts/<TICKET>.json "$NONCE" > /tmp/watch-<TICKET>.log 2>&1 &
    ```
    The nonce must also be handed to the agent in its brief, since it has to echo it back.

**Agent permissions.** opencode gates file access behind interactive
`Allow once / Allow always / Reject` dialogs — the demo hit two, one for reading the skills
dir and one for writing the artifacts dir, each stalling the run until answered. Unattended
sandbox agents must launch with permissions pre-granted (config or `--auto`); otherwise the
fleet silently parks on a modal. Inside a disposable sandbox with a repo-scoped PAT, broad
auto-approval is the right trade — that isolation is the entire point of moving off local
worktrees.

**Phase C — teardown**
14. On `HANDOFF_ACK`: fetch artifacts, then `herdr pane release-agent`, `herdr pane close`.
15. `DELETE /api/sandbox/{id}/ssh-access` (revoke before destroy — cheap insurance).
16. `DELETE /api/sandbox/{id}`.
17. Verify `GET /api/sandbox` shows none of the batch's labels remaining. **Bill safety is
    a verification step, not an assumption** — my own spike left 3 sandboxes running.

## 6a. Centralised credentials

Credentials live in **one place**, not in a per-repo `.env`, so the setup works from any
repo and any shell. Two options, both installed:

**Keychain-backed (preferred — nothing in plaintext at rest):**

```sh
security add-generic-password -U -a "$USER" -s "fleet:DAYTONA_API_KEY" -w '<key>'
eval "$(~/.fleet/env-keychain.sh)"      # exports all three
```

**Flat file (simpler, adequate):**

```sh
set -a; . ~/.fleet/env; set +a          # chmod 600
```

Verified working from `/tmp` with no `.env` present: `daytona list` authenticated and the
PAT resolved `makerdock/fleet-skills`. `daytona login --api-key` only needs running once
per machine — it writes a profile, after which the CLI needs no env var at all.

Skills should source `~/.fleet/env` (or the keychain loader) themselves rather than assume
a `.env` in the working directory. Once migrated, delete the per-repo `.env` — a second
copy of a live PAT is a second thing to rotate and a second thing to leak.

**Do not put these in `~/.claude/settings.json`'s `env` block.** It works and applies to
every session, but that file is mode 644 and is the kind of thing people paste into issues.
Keep secrets in a 600 file or the Keychain.

## 6b. The one-liners (use the CLI, not curl)

`daytona` CLI v0.204.0 installed via `brew install daytonaio/cli/daytona`. It authenticates
non-interactively — **no OAuth flow needed**:

```sh
daytona login --api-key "$DAYTONA_API_KEY"     # writes a profile, once per machine
```

**The CLI cannot do the scripted parts.** Two hard limits, both verified:

- `daytona ssh NAME 'cmd'` → `accepts 1 arg(s), received 2`. It cannot run a one-shot
  command; it is only an interactive attach.
- `daytona exec` *can* run commands but **swallows stdin** — a piped heredoc arrived as
  **0 bytes** — and drops stdout lines.

Every provisioning step pipes something, so scripted work goes through
**`~/.fleet/sbx-launcher.sh`**, which mints a token from the API and execs raw `ssh`
(PTY only when interactive; forcing one breaks piped stdin).

```sh
# provision (~1-2 s)
daytona create --name fleet-CAP-411 --snapshot daytona-large \
  --auto-stop 15 --auto-delete 180 --ttl 240 -l fleet=batch7 -l ticket=CAP-411

# push secrets — stdin, never argv, never -e (env is readable via the API)
printf '%s\n' "export GITHUB_TOKEN=$PAT" \
  | ~/.fleet/sbx-launcher.sh fleet-CAP-411 'umask 077; cat > ~/.fleet-env'

# provision inside
~/.fleet/sbx-launcher.sh fleet-CAP-411 'npm i -g opencode-ai'
tar czf - fleet-task fleet-researcher \
  | ~/.fleet/sbx-launcher.sh fleet-CAP-411 'mkdir -p ~/.claude/skills && tar xzf - -C ~/.claude/skills'

# attach it to a herdr pane — this is the whole integration
herdr pane run <pane> "daytona ssh fleet-CAP-411"          # interactive: CLI is fine here
herdr pane run <pane> ". ~/.fleet-env && cd ~/work/repo && opencode"
herdr pane send-keys <pane> enter
herdr pane report-agent <pane> --source fleet-sbx --agent opencode --state working

# collect + teardown
~/.fleet/sbx-launcher.sh fleet-CAP-411 'cat ~/work/artifacts/CAP-411.json'
daytona delete fleet-CAP-411
```

**One-time prerequisite.** `daytona ssh` prompts for host-key trust on first use, which
hangs an unattended pane forever. Seed it once:

```sh
ssh-keyscan -t ed25519 ssh.app.daytona.io >> ~/.ssh/known_hosts
```

Two caveats. The CLI is a version behind the API (v0.204.0 vs v0.205.0) and prints a
warning on every call — harmless, but filter it before parsing output. And `daytona list`
output is human-formatted, not JSON; for anything the orchestrator must **parse**, keep
using the REST API, which returns clean JSON. Rule of thumb: **CLI for actions, API for
queries.**

## 7. The launcher script (REQUIRED — see 6b)

Generated per sandbox; keeps the token out of pane scrollback and out of `ps`.

```sh
#!/bin/zsh
# fleet sandbox launcher — sandbox <id>
# -t forces PTY allocation so the remote TUI renders live in the herdr pane.
exec ssh -t \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=~/.fleet/known_hosts \
  -o ServerAliveInterval=20 -o ServerAliveCountMax=3 \
  <token>@ssh.app.daytona.io "$@"
```

`ServerAlive*` matters: without it a silent NAT timeout leaves the pane looking alive
while the agent is gone — the failure mode that is hardest to notice.

## 8. Delivering the skills

`fleet-task` and `fleet-researcher` must exist in the sandbox. Two options:

**Preferred — stream a tarball over the existing SSH channel.** No extra repo grant,
works even if the skills repo is private or dirty locally:

```sh
tar czf - -C /Users/utkarsh/Documents/code/fleet-skills fleet-task fleet-researcher \
  | launcher 'mkdir -p ~/.claude/skills && tar xzf - -C ~/.claude/skills'
```

**Alternative — `git clone` `makerdock/fleet-skills`** in the sandbox. Cleaner
provenance, but couples every run to that repo being readable by the PAT and pushes
you toward committing work-in-progress skills.

Both skills need edits for the sandbox harness, because their current text hard-codes
assumptions that are now false:

- `fleet-researcher` calls `herdr agent prompt <parent-pane-id>` directly. In a sandbox
  there is no herdr binary and no socket. Replace with the marker protocol (§5.1).
- `fleet-researcher` requires `test "${HERDR_ENV:-}" = 1`. That check will fail. It must
  become "either HERDR_ENV=1, or FLEET_SANDBOX=1 and markers are the channel".
- `fleet-task` says "your worktree already exists and was created by herdr". In v2 the
  checkout is a clone inside the sandbox. The prohibition on creating worktrees stands;
  the rationale changes.
- Both must be told the repo is at `/work/repo` and artifacts at `/work/artifacts`,
  outside the repo tree so a YOLO-mode agent cannot commit them.

## 9. Credentials

The current model — one fine-grained PAT written to `~/.fleet-env` — is fine for a
single org and is what's wired up today. Its limits, unchanged from the earlier analysis:

- one fine-grained PAT covers exactly one resource owner; N orgs → N tokens
- a PAT cannot enforce branch-scoped pushes, so compensate with a **ruleset on `main`
  requiring PRs**
- the Workflows permission is deliberately withheld, so any ticket touching
  `.github/workflows/` will fail to push — call that out in the brief

Do **not** solve multi-org with a classic PAT: its `repo` scope is full read/write to
every repo in all 7 orgs, living inside a YOLO-mode VM. The GitHub App path (short-lived,
per-installation tokens) remains the correct answer when a second org appears.

New, sandbox-specific rules from this spike:
- write secrets via stdin, never argv (§6.5)
- never snapshot a sandbox that has had secrets written to it (B5)
- revoke SSH access explicitly at teardown rather than relying on expiry (§6.15)

## 10. Phasing

**Phase 0 — hygiene (now).** Delete snapshot `fleet-base-v1`; rotate the PAT and DeepSeek
key; top up to Tier 2.

**Phase 1 — prove the loop end-to-end (½ day).** One sandbox, one `fleet-researcher`
assignment, real artifact, marker → `report-agent` → `agent prompt` → parent parses →
`HANDOFF_ACK` → teardown. This is the only genuinely unproven part of the design: the
primitives are all verified (V4, V5, V6), their composition is not.

**Phase 2 — `fleet-sandbox` helper.** Extract Phase A/B/C into a script so the skills
call one command instead of ten API calls. Include the marker watcher.

**Phase 3 — skill edits.** Rewrite the sandbox-affected sections of `fleet-researcher`
and `fleet-task` (§8); add a sandbox branch to `fleet-dispatch`/`fleet-planner` that
swaps `worktree create` for `fleet-sandbox up`.

**Phase 4 — batch of 6.** Full planning fleet in sandboxes. Verify the teardown
accounting: zero sandboxes remaining, cost within ~$3.

## 11. Open questions

1. ~~Does herdr's native detector recognise a TUI over SSH?~~ **Answered: no.** See §5.3.
2. Does a **Daytona volume** preserve egress where a custom snapshot does not (B2)? If so,
   volumes give dependency caching without Tier 3. Only worth asking if boot time ever hurts.
3. Does Tier 2 fix B2? Probably not — network customisation is documented as Tier 3+ —
   but it is a $25 experiment. Moot while snapshots stay deferred.
4. Does a **Claude Code** TUI behave better than opencode over SSH (paint, paste, gating)?
   Untested — there is no `ANTHROPIC_API_KEY` in `.env`, so the demo used DeepSeek. Worth
   checking before committing the fleet to one harness.
5. ~~Marker-watcher polling interval vs. cost.~~ **Moot** — `herdr pane wait-output` blocks
   server-side and returns on arrival, so there is no interval to tune and no poll loop.
6. Does `wait-output` survive a long idle without the connection dropping? Tested to 40 s
   only; the watcher defaults to a 2 h timeout, which is untested at that duration.

## 12. Demo log (2026-08-19, executed)

A single `fleet-researcher`-style assignment, start to finish, in a live Daytona sandbox:

1. `POST /api/sandbox` → ready in **1 s** (`daytona-large`, 4 CPU/8 GB).
2. `POST /ssh-access` → token; launcher script written locally.
3. Egress verified: npm 200, github 200, models.dev 200, deepseek 401 (reachable).
4. Secrets pushed over **stdin**; `~/.fleet-env` at 0600.
5. `npm i -g opencode-ai`; DeepSeek key proven with a live completion (`DEEPSEEK_OK`).
6. Skills shipped: `tar czf - fleet-task fleet-researcher | ssh … tar xzf - -C ~/.claude/skills`.
7. Repo cloned with the PAT; **remote URL reset afterwards so the token is not left in
   `.git/config`**.
8. `herdr pane split` → `w4E:p7`; SSH shell connected; `opencode` started inside it.
   **TUI rendered live in the pane** (`~/work/repo:main`, `DeepSeek Chat`).
9. `report-agent` → appeared in `herdr agent list` as `sbx-researcher-01 / opencode / idle`.
10. Task sent with `pane run` + explicit `send-keys enter`.
11. Agent hit a permission gate → pushed `blocked`; herdr reported
    `sbx-researcher-01 blocked`. Cleared it; pushed `working`.
12. Agent read the skill, ran `ls`/`git rev-parse`, wrote `demo.json`, and emitted
    `@@FLEET HANDOFF_READY …@@` after **2m 38s**.
13. Watcher saw the marker, pushed `idle` (herdr showed `done`), fetched the artifact over
    SSH, and relayed `HANDOFF_READY` to the parent pane.

Artifact retrieved intact:

```json
{ "stage": "audit", "repo": "repo",
  "skills": ["fleet-researcher", "fleet-task"], "git_short_sha": "7fe8946" }
```

Cost of the demo: roughly **$0.06** (≈11 minutes at $0.332/hr).

What the demo did *not* cover: the return leg. No branch was cut, no commit, no push, no
PR — so the PAT was exercised for `clone` only, not for `push`. That is the first thing
Phase 1 should close, because it is where the ruleset-on-`main` assumption (§9) gets tested.
