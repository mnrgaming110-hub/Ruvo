# RUVO engineering

RUVO includes the Flutter app in mobile/black_delivery_app, the FastAPI backend in backend/app, and PostgreSQL. Continue from the existing implementation and preserve unfinished local work.

## How Codex handles work

- Start from a task with an outcome and acceptance criteria. Read prior audit notes and the relevant code before making changes. Reuse completed checks where the evidence still applies.
- The lead Codex task owns scope, sequencing, integration, and the pull request. Keep a single owner for overlapping changes. Give independent Flutter and backend/database work separate branches or worktrees when it can proceed safely in parallel.
- The implementation pass makes the smallest coherent change and runs relevant checks. The review pass inspects the diff for regressions, authentication and authorization mistakes, data exposure, and migration risks. The QA pass verifies the acceptance criteria and records commands, results, and any skipped checks. Use a separate Codex review task when available.
- Open a pull request with the user-visible outcome, verification, and any migration or rollback requirements. The release owner approves merges and production changes. Ask before changing production data, credentials, deployment or repository access.

## Cloud development

- Use the approved private GitHub repository as the source of truth. Work on task branches and require passing CI before merge. Keep production deployments and credentials outside the development environment.
- Use disposable PostgreSQL and test-only credentials. Stub SMS in routine checks. Keep .env files, signing material, database backups, local logs, and customer data out of Git and pull requests.
- Run Flutter analysis and tests from mobile/black_delivery_app. Record reproducible backend dependency installation, database initialization, and test commands as part of the first cloud setup task. Verify backend startup and an API smoke check with disposable PostgreSQL before calling the cloud environment ready.
