# RUVO multi-cloud staging gate

The verified Hostless probe is NOT a RUVO backend. Keep the live Deplexo route unchanged.
Provision no paid resources. Hostless free allocation may change; qualify at 512 MiB.

## Configuration (secret values only via provider secret manager)
- APP_ENV=staging, APP_DEBUG=false
- CLOUD_ROLE=standby, CLOUD_SECURE_DB=true
- DB_HOST, DB_PORT, DB_NAME, DB_USER, DB_PASSWORD: existing PostgreSQL endpoint, initially a separate read-only test principal
- DB_SSLMODE=verify-full: provider CA and hostname must validate; do not downgrade
- DB_POOL_SIZE=1, DB_MAX_OVERFLOW=0 for standby
- JWT_SECRET and OTP_SECRET: nonproduction values for isolated standby probe; approved shared secrets only for a later cutover
- Docker context backend, Dockerfile relative to context, PORT=8000 if required.
- No Firebase/SMS/AI credentials on standby. No local disk required by this probe.

## Gates before enabling traffic
1. Verify provider billing hard limit and current free quota.
2. Verify DB TLS, network reachability, schema and backup restoration against isolated test DB.
3. Audit menu GET repair writes, order idempotency, notification side effects, sessions, public URLs and assets.
4. Test real order lifecycle and concurrent requests at both 128 and 512 MiB with synthetic users only.
5. Verify external monitoring, then prove old writer is fenced before promoting the new writer.
6. Obtain approval for production secrets, promotion, or routing changes.

## Failover policy
Standby serves only GET /health and /health/db. No automatic promotion or request replay.
A healthy standby is not eligible for customer traffic until the gates above pass.
Never replay checkout, OTP or status mutations on a timeout; reconcile the original outcome.
No active-active deployment until cross-instance idempotency and notification deduplication pass.
The existing active mode remains unchanged. Environment role is not a distributed writer lock.

## Memory Guardian staging setup
- MEMORY_GUARD_ENABLED=true (default false for unchanged existing deployments)
- MEMORY_GUARD_MAX_INFLIGHT=12; MEMORY_GUARD_HEAVY_INFLIGHT=1
- MEMORY_GUARD_WARN_PERCENT=75; MEMORY_GUARD_CRITICAL_PERCENT=90
- One Uvicorn process only: admission counters are process-local.
- Unknown cgroup limit blocks known heavy routes while preserving core routes.
- HTTP 429 with Retry-After is intentional load shedding, not an outage.
- Health endpoints bypass this guard; infrastructure concurrency limits still apply.
- Thresholds and path coverage require load testing before production activation.
- Failover policy is a pure decision helper: no routing, promotion or writer fencing is implemented.
- Hostless must use a dedicated read-only test database credential and TLS trust roots; never copy live secrets to the probe repo.

## Hostless qualification batch
Use the verified Docker image from the engineering branch, working directory /backend,
Dockerfile path Dockerfile, one instance, no disk, HTTP /health every 10 seconds.
Prefer free 512 MiB or higher only after billing confirmation. Keep the probe separate
until capacity and cost are checked; never provision overlapping paid instances.
Use isolated PostgreSQL, not production, with verify-full TLS and standby configuration.
No deploy is performed by CI. CI uses the same built image at 128, 512 and 1024 MiB;
larger tests use 0.3 vCPU conservatively and 90 requests across health, DB and menus.
These are limited synthetic workloads, not user capacity claims.

## Incident monitoring
The scheduled workflow runs every six hours on the default branch only. It probes
Deplexo API and DB and the Hostless test API (no DB). It confirms failure three times.
Optional dedicated RUVO_TELEGRAM_BOT_TOKEN and RUVO_TELEGRAM_CHAT_ID secrets enable
one alert per failed run; no paid broadcasting, no production action. Repeated runs
may repeat alerts; no cross-run incident state or recovery notices yet.
The schedule is not active from the engineering branch. No secrets required for CI.

## Transaction checks
Existing customer row locking and unique (customer_id, request_key) protect keyed
checkout retries. CI now tests simultaneous calls using independent PostgreSQL sessions.
Legacy unkeyed requests, schema differences, notification delivery and actual writer
fencing still require verification. No automatic replay or promotion is authorized.

## Integration preflight
Use Hostless existing free allocation only after rechecking pricing and remaining quota.
For the actual RUVO standby, authorize only the required repository and use the engineering
branch, /backend working directory, Dockerfile, port 8000, HTTP /health. Disable automatic
deployments and review apps. Do not create a second billable instance. Keep the current probe
until the isolated TLS PostgreSQL credentials and CA trust are ready.
DB_SSLROOTCERT may specify the provider CA file (or system trust bundle if appropriate);
DB_SSLMODE=verify-full remains mandatory. Standby PostgreSQL sessions default to read-only;
this is defense in depth, not a substitute for a restricted database principal.
Use a separate test database, no customer records, no real OTP/FCM credentials.

## APK build gate
The opt-in PR label ruvo-qa-apk triggers only on PR #3 from the same engineering repository.
Before adding it, verify remaining free Actions minutes, set repository variable
RUVO_QA_BUILD_APPROVED=true and RUVO_ANDROID_HIGHEST_ISSUED to the verified maximum
issued code across both apps. The existing Firebase JSON secret must include both packages.
One job builds both flavors, verifies package/version/signature and stores artifacts for one day.
No production signing key, publishing, installation or device changes. Generated runner debug
signatures normally differ from existing installed apps. Do not uninstall existing apps.
Update the external issuance ledger before another build; the workflow does not mutate it.
The APKs target the existing staging API, not the Hostless health-only probe.

## Activation limits
Neither Hostless nor Telegram management credentials are available through the GitHub connector.
No production branch update: the six-hour scheduled monitor cannot activate from a PR branch.
Use a separate monitoring repository or external scheduler after quota confirmation.
