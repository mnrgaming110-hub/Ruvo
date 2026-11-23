# RUVO cloud setup

Start with an empty staging database and test-only credentials. Keep any migration of live data as a separate release decision.

## Local verification

Use Python 3.12 and a disposable PostgreSQL instance. The following PowerShell commands start a temporary instance using Docker. Use Docker only for the test instance and never point the test suite at a shared database.

```powershell
docker run --rm -d --name ruvo-postgres-test -p 127.0.0.1:55439:5432 -e POSTGRES_USER=ruvo_test -e POSTGRES_PASSWORD=disposable -e POSTGRES_DB=ruvo_provider_test postgres:17
docker exec ruvo-postgres-test pg_isready -U ruvo_test -d ruvo_provider_test
Set-Location backend
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
$env:DB_HOST = '127.0.0.1'
$env:DB_PORT = '55439'
$env:DB_NAME = 'ruvo_provider_test'
$env:DB_USER = 'ruvo_test'
$env:DB_PASSWORD = 'disposable'
$env:DB_SSLMODE = 'disable'
$env:JWT_SECRET = .\.venv\Scripts\python.exe -c 'import secrets; print(secrets.token_hex(32))'
$env:OTP_SECRET = .\.venv\Scripts\python.exe -c 'import secrets; print(secrets.token_hex(32))'
$env:APP_ENV = 'test'
$env:RUVO_PROVIDER_LIMITS_TEST = '1'
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
docker stop ruvo-postgres-test
```

Proceed after `pg_isready` reports that PostgreSQL accepts connections. The test starts the app, creates the schema, checks `/health/db`, and exercises OTP and translation with stubbed providers. Use a fresh database for each run.

## Staging deployment

1. Deploy the private repository’s approved staging revision as a container using `backend` as the build context and `backend/Dockerfile` as the Dockerfile. Start with one API replica while the startup code creates the schema. Configure the platform's HTTPS endpoint and use `GET /health` for its health probe.
2. Create an empty managed PostgreSQL database with private connectivity to the API. Enter `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, and `DB_PASSWORD` in the platform's environment or secret store. Set `DB_SSLMODE=verify-full` and install the provider's CA using `PGSSLROOTCERT` when required. The initial database identity needs schema creation privileges.
3. Set `APP_ENV=staging` and `APP_DEBUG=false`. Generate independent random values for `JWT_SECRET` and `OTP_SECRET`. Store staging Textbee and OpenAI credentials through the provider's secret interface if those integrations are needed. Give OpenAI an explicit translation model and menu scan model for the features being tested. If deploying the web app, set `WEB_APP_ORIGIN` to its exact HTTPS origin.
4. Configure the forwarded-client trust boundary at the ingress and set Uvicorn's `FORWARDED_ALLOW_IPS` to the trusted proxy addresses or networks. Verify that the backend sees the actual client address before testing OTP limits behind the proxy.
5. Verify `/health` and `/health/db` via the staging endpoint. Build a test Flutter app with the staging hostname, then check sign-in and a delivery flow over mobile data with the development laptop off. Use test accounts. Leave Android production signing and distribution for the release step.

From `mobile/black_delivery_app`, after substituting the real staging URL:

```powershell
flutter analyze
flutter test
flutter build apk --debug --flavor customer --dart-define=RUVO_API_URL=https://ruvo-staging.example.com
flutter build apk --debug --flavor driver --dart-define=RUVO_API_URL=https://ruvo-staging.example.com
```

For staging rollback, redeploy the previous working image. Keep the database intact. Before production, confirm the chosen database strategy and release rollback steps with the release owner. The startup schema creation creates missing tables. Changes to existing table definitions require a migration.

## Northflank Sandbox

Use a Sandbox project named `ruvo-staging`. Check whether Asia South Delhi or Asia Southeast is available on the Sandbox account before selecting the region. Create one combined build and deployment service and one PostgreSQL add-on using configurations within the Sandbox allowance. [Plan limits](https://northflank.com/pricing) · [Project setup](https://northflank.com/docs/v1/application/getting-started/create-a-project)

- Build the approved staging branch from the private RUVO repository. Select the Dockerfile build type, Dockerfile path `/backend/Dockerfile`, and build context `/backend`. Expose the API on HTTP port `8000` through Northflank's public HTTPS endpoint. [Dockerfile builds](https://northflank.com/docs/v1/application/build/build-with-a-dockerfile)
- Create a fresh PostgreSQL add-on with TLS enabled and public access disabled. Link its standard connection details to the API service through a secret group using the `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, and `DB_PASSWORD` aliases. Install the provider CA if needed for `DB_SSLMODE=verify-full`. Set the remaining staging settings above in the service's runtime environment. [PostgreSQL setup](https://northflank.com/docs/v1/application/databases-and-persistence/deploy-databases-on-northflank/deploy-postgresql-on-northflank)
- Once both health endpoints respond through the Northflank HTTPS URL, use that URL as `RUVO_API_URL` for the mobile test builds.
