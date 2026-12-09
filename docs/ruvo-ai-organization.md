# RUVO AI organization — bounded activation
Six existing specialist roles run with two concurrent workers, at most six Gemini calls
per invocation, no retries or model fallback. The operator confirmed free-tier eligibility.
The existing GitHub secret is injected only into the model step; no secret value is stored.
Only public health diagnostics are sent to Gemini. Model proposals remain untrusted advice.
The independent deterministic report verifier checks the six responses, commit identity,
cloud evidence and blocked release status without receiving the model key.
The workflow is restricted to PR 3 from the engineering branch or manual dispatch on that
branch. It uses existing GitHub Actions capacity; no paid service is provisioned.
Free eligibility does not guarantee remaining quota. Keep paid billing disabled; stop on
quota errors. Repeated dispatch consumes quota. No continuous model schedule is enabled.
No model-generated shell commands, patches, deployments, payment or production writes.
Full delivery lifecycle, APK signatures, cloud recovery credentials and release approval
remain separate qualification requirements. Health probes do not prove order delivery.
