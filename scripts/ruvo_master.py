"""Single-command staging readiness controller. No infrastructure mutations."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from ruvo_hostless_inspect import inspect, ROUTES
from ruvo_incident_monitor import inspect as health_inspect, TARGETS

ROOT = Path(__file__).resolve().parents[1]

def run_all(offline=False):
    report = {}
    suite = unittest.defaultTestLoader.discover(str(ROOT / "scripts"), pattern="test_ruvo_*.py")
    result = unittest.TextTestRunner(verbosity=1).run(suite)
    report["offline_safety_tests"] = {"status": "passed" if result.wasSuccessful() else "failed", "count": result.testsRun}
    version = subprocess.run([sys.executable, str(ROOT / "scripts/ruvo_version_guard.py"), "--self-test"], timeout=30, capture_output=True)
    report["version_guard"] = {"status": "passed" if version.returncode == 0 else "failed"}
    token = os.getenv("HOSTLESS_API_KEY", "")
    if offline:
        report["hostless_access"] = {"status": "skipped", "reason": "offline mode"}
        report["external_health"] = {"status": "skipped", "reason": "offline mode"}
    elif not token:
        report["hostless_access"] = {"status": "blocked", "reason": "HOSTLESS_API_KEY unavailable in this process"}
    else:
        checks = {}
        for path in ROUTES:
            try:
                ok, detail = inspect(path, token)
            except ValueError:
                ok, detail = False, "credential validation failed"
            checks[path] = {"ok": ok, "detail": detail}
        report["hostless_access"] = {"status": "passed" if len(checks) == len(ROUTES) and all(v["ok"] for v in checks.values()) else "blocked", "checks": checks}
    if not offline:
        checks = {}
        for target in TARGETS:
            try:
                name, ok, detail = health_inspect(target)
                checks[name] = {"ok": ok, "detail": detail}
            except Exception:
                checks[target[0]] = {"ok": False, "detail": "unverified"}
        report["external_health"] = {"status": "passed" if all(v["ok"] for v in checks.values()) else "unverified", "checks": checks}
    if offline:
        report["hostless_recovery"] = {
            "status": "skipped",
            "reason": "offline mode"
        }
    else:
        try:
            from ruvo_hostless_recovery import classify, provider_state, recovery_gate
            state = provider_state()
            report["hostless_recovery"] = {
                "health": classify(),
                "provider_status": state.get("status"),
                "tier": state.get("tier"),
                "safety_gate": recovery_gate(state),
                "mode": "read-only"
            }
        except Exception as exc:
            report["hostless_recovery"] = {
                "status": "blocked",
                "reason": type(exc).__name__
            }

    report.update({
        "billing": {"status": "blocked", "reason": "free entitlement and hard spending limit not verified"},
        "hostless_deploy": {"status": "blocked", "reason": "no authorized write access or isolated database connectivity proof"},
        "database": {"status": "blocked", "reason": "isolated Hostless database not verified"},
        "automatic_recovery": {"status": "blocked", "reason": "provider write access and cost gate not verified"},
        "automatic_failover": {"status": "blocked", "reason": "writer fencing and live transaction qualification required"},
        "android_build": {"status": "blocked", "reason": "separate opt-in workflow requires quota and version ledger approval"},
        "telegram": {"status": "not activated", "reason": "live delivery not verified"},
    })
    print(json.dumps(report, indent=2))
    print("No production, infrastructure, billing, or device mutations performed.")
    audit_ok = result.wasSuccessful() and version.returncode == 0
    if not offline:
        audit_ok = audit_ok and report["hostless_access"]["status"] == "passed" and report["external_health"]["status"] == "passed"
    return 0 if audit_ok else 1

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for flag in ("--all", "--staging-only", "--zero-cost"):
        parser.add_argument(flag, action="store_true", required=True)
    parser.add_argument("--offline", action="store_true")
    args = parser.parse_args()
    return run_all(args.offline)

if __name__ == "__main__":
    raise SystemExit(main())
