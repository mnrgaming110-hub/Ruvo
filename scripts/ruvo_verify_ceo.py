"""Independent deterministic report gate; no model key or execution of proposals."""
import json
import os
from pathlib import Path
from ruvo_engineering_evidence import CHECKS, review_queue
from ruvo_parallel_plan import phase_register
from ruvo_acceptance import acceptance_gaps

def main():
    report = json.loads(Path("ruvo-ceo-report.json").read_text())
    roles = {"cloud", "software", "security", "quality", "finance", "innovation"}
    agents = report["agents"]
    engineering = report.get("engineering_checks", {})
    checks = {
        "engineering_schema": set(engineering) == set(CHECKS) and all(v in {"passed", "failed", "unverified"} for v in engineering.values()),
        "engineering_passed": set(engineering) == set(CHECKS) and all(v == "passed" for v in engineering.values()),
        "review_queue_consistent": report.get("review_queue") == review_queue(engineering),
        "eight_workstreams_registered": report.get("parallel_phases") == phase_register(),
        "acceptance_gaps_disclosed": report.get("phase_acceptance") == acceptance_gaps(),
        "six_roles": set(agents) == roles,
        "six_calls": report["model_calls_attempted"] == 6,
        "bounded_fallback": type(report.get("fallback_attempts")) is int and report["fallback_attempts"] in (0, 1),
        "six_responses": all(a.get("state") == "advisory" and bool(a.get("proposal")) for a in agents.values()),
        "correct_commit": report["commit"] == os.getenv("GITHUB_SHA", "local"),
        "release_blocked": report["supervisor"]["release"] == "blocked",
        "cloud_evidence": set(report["evidence"]) == {"Deplexo", "Hostless probe"},
    }
    for name, passed in checks.items():
        print(f"{name}: {'PASS' if passed else 'FAIL'}")
    print("Cloud health (not a release qualification):")
    for name, detail in report["evidence"].items():
        print(f"{name}: {detail['status']} / {detail['detail']}")
    return 0 if all(checks.values()) else 1

if __name__ == "__main__":
    raise SystemExit(main())
