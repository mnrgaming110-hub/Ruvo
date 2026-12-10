"""Hostless recovery safety gate. Read-only by default."""
import json
import subprocess
import time
from ruvo_health_monitor import probe

PROJECT = "6b198a54cf3a89b8b6098df8"
APP = "ruvo-test"
APP_ID = "6b1990962ef696eb649451b3"
BASE = "https://ruvo-test.hostless.app"
CLI = ["wsl", "-e", "hostless", "--project", PROJECT]


def provider_state():
    result = subprocess.run(
        CLI + ["--json", "info", "apps", APP],
        capture_output=True, text=True,
        timeout=30, check=True
    )
    data = json.loads(result.stdout)
    if data.get("id") != APP_ID:
        raise ValueError("Application identity mismatch")
    return data


def classify():
    api = probe(BASE, "/health", "status", "healthy")[0]
    if not api:
        return "API_FAILURE"

    db = probe(BASE, "/health/db", "database", "connected")[0]
    return "HEALTHY" if db else "DATABASE_FAILURE"


def recovery_gate(data):
    if data.get("id") != APP_ID:
        return "IDENTITY_MISMATCH"
    if data.get("tier") != "FREE":
        return "COST_GATE_BLOCKED"
    for key in (
        "pendingDeployment", "pendingBuild",
        "scaledDown", "pausedBySpendLimit",
        "pausedByHostless", "scaledDownByOverdue",
        "scaledDownBySpendLimit", "deleted"
    ):
        if data.get(key) is not False:
            return "SAFETY_GATE_BLOCKED"
    if data.get("resourceRestriction") is not None:
        return "RESOURCE_RESTRICTED"
    if data.get("status") != "RUNNING":
        return "PROVIDER_STATE_REVIEW"
    return "ELIGIBLE_FOR_REVIEW"


def main():
    for attempt in range(3):
        status = classify()
        if status == "HEALTHY":
            print("HEALTHY: No recovery required")
            return 0
        if status == "DATABASE_FAILURE":
            print("DATABASE_FAILURE: No application redeploy")
            return 1
        if attempt < 2:
            time.sleep(15)

    try:
        print("Recovery gate:", recovery_gate(provider_state()))
    except Exception as exc:
        print("Recovery blocked:", type(exc).__name__)

    print("Read-only mode: No infrastructure changed")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
