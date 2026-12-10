# RUVO autonomous execution (card-free, laptop-off capable)

## What runs where

| Piece | File | Role |
|---|---|---|
| Provider selection | `scripts/ruvo_provider_controller.py` | Pick Gemini → Groq → local Ollama in order; persisted daily quota + 429 cooldown; fail-closed without key **and** operator free-tier confirmation. No retries. |
| Autonomous runner | `scripts/ruvo_autonomous_runner.py` | Read-only: canonical memory summary, full `test_ruvo_*.py` regression, public staging probes, provider-config booleans, Telegram alert on failure (or `RUVO_TELEGRAM_DIGEST=1`). Writes `ruvo-autonomous-report.json`. Never pushes/merges/deploys/calls models. |
| Cloud trigger | `.github/workflows/ruvo-autonomous.yml` | Hourly cron (`17 * * * *`), manual dispatch, and PR-paths trigger for QA evidence. `contents: read` only. |
| Ledger claims | `scripts/ruvo_ledger_cli.py` + `scripts/ruvo_execution_control.py` | Atomic non-force fast-forward publish of claim/finish transactions to `cloud-engineer/qa-foundation`. |
| CEO agents | `scripts/ruvo_ai_team.py` (existing) | Six bounded advisory agents; unchanged by this system. |

## Card-free cloud execution — honest constraints

- Execution host is **GitHub Actions on GitHub-hosted runners**. The repo is
  private, so runs consume the account's included Actions minutes (verify the
  current allowance in repo Settings → Billing; do not assume a figure).
  A runner-only run is small (no Flutter/backend build): measure from the
  Actions tab before relying on an hourly cadence, and drop to every 6 hours
  (like `ruvo-health.yml`) if minutes tighten.
- **GitHub rule:** `schedule` and `workflow_dispatch` only fire when the
  workflow file exists on the **default branch** (`main`, which currently has
  no workflows). Until the owner approves merging this workflow to `main`,
  the cron is inert; QA evidence comes from the `pull_request` trigger on
  PR #3, and the runner can be executed locally or via `gh workflow run`
  once the file is on `main` (dispatch can then target the QA ref).
  No merge is performed by this system.
- Scheduled runs can be delayed or dropped by GitHub under load (minute 17
  avoids the busiest slot). Treat the runner as best-effort hourly
  observability, not a precise scheduler. The existing 6-hourly
  `ruvo-health.yml` remains the outage gate.
- Free AI providers are used only when the operator has confirmed free-tier
  eligibility: Gemini via `RUVO_AI_FREE_QUOTA_VERIFIED=true` (secret
  `RUVO_AGENT_GEMINI_API_KEY` already configured), Groq via
  `RUVO_GROQ_FREE_VERIFIED=1` + optional `GROQ_API_KEY` secret (not yet set,
  so Groq stays unavailable), local Ollama only with `RUVO_LOCAL_ENABLED=1`
  on a developer machine (never in CI). Daily per-provider call caps and
  cooldowns persist in `RUVO_PROVIDER_STATE_FILE` when set.
- Telegram alerts use `RUVO_TELEGRAM_BOT_TOKEN` / `RUVO_TELEGRAM_CHAT_ID`
  secrets. **As of 2026-12-09 these secrets are not set**, so live alert
  delivery is unverified: the runner and health monitor report
  "pending/not configured" instead of pretending delivery. Setting them is
  an owner-only action (create a bot via BotFather, add two repo secrets).

## Recovery (any future agent, laptop-independent)

1. Read all seven canonical files at current QA-branch HEAD
   (`AGENTS.md`, `MASTER_PLAN.md`, `TASK_REGISTRY.json`, `PROJECT_STATE.json`,
   `ERROR_HISTORY.json`, `HANDOVER.md`, `VERIFICATION_LOG.md`).
2. `python scripts/ruvo_ledger_cli.py next` — shows active/eligible/verified.
3. Claim only eligible tasks in one batch; the CLI publishes one atomic
   non-force commit. If its expected-head check fails, someone else won the
   race: re-read HEAD and re-plan, never force-push.
4. Implement, run `python -m unittest discover -s scripts -p 'test_ruvo_*.py'`,
   push to the QA branch, wait for independent Actions evidence, then finish
   each task with that evidence (commit SHA + run URL). Never mark verified
   from local runs alone.
5. Update `HANDOVER.md` / `VERIFICATION_LOG.md` in the same batch.

## Hard limits (unchanged)

No paid services, no production writes, no merges or deployments without
owner approval, no secrets in the repo, no model calls from the scheduled
runner, no healing/restart actions against staging infrastructure.
