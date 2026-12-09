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
