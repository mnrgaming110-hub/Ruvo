"""Read-only autonomous cloud runner: memory, regression, probes, Telegram summary.

Authority: advisory/observability only. This runner never claims or finishes
ledger tasks, never pushes, merges, deploys, calls cloud management APIs, or
spends AI quota (no model calls). Ledger publication stays with
ruvo_ledger_cli.py; outage gating stays with ruvo-health.yml.
"""
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

from ruvo_execution_control import continuation, read
from ruvo_incident_monitor import inspect_all, notify
from ruvo_provider_controller import configured_providers

ROOT = Path(__file__).resolve().parents[1]


def git_snapshot(root=ROOT, run=subprocess.run):
    def git(*args):
        result = run(["git", *args], cwd=root, capture_output=True, text=True,
                     timeout=20, check=False)
        if result.returncode != 0:
            raise ValueError("git unavailable")
        return result.stdout.strip()

    try:
        dirty = [line[3:] for line in git("status", "--porcelain").splitlines() if line]
        return {"branch": git("branch", "--show-current") or "detached",
                "head": git("rev-parse", "HEAD"),
                "dirty_count": len(dirty), "dirty_paths": dirty[:20]}
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {"branch": "unverified", "head": "unverified",
                "dirty_count": -1, "dirty_paths": []}


def run_regression(root=ROOT, run=subprocess.run):
    try:
        timeout = min(max(int(os.getenv("RUVO_RUNNER_TEST_TIMEOUT", "300")), 10), 900)
    except ValueError:
        timeout = 300
    try:
        result = run([sys.executable, "-m", "unittest", "discover", "-s", "scripts",
                      "-p", "test_ruvo_*.py"], cwd=root, capture_output=True,
                     text=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return {"status": "unverified", "returncode": None, "tests": None}
    match = re.search(r"Ran (\d+) tests", result.stderr or "")
    return {"status": "passed" if result.returncode == 0 else "failed",
            "returncode": result.returncode,
            "tests": int(match.group(1)) if match else None}


def build_report(memory, regression, probes, git, providers, telegram):
    return {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "git": git,
        "continuation": continuation(memory["TASK_REGISTRY.json"]),
        "regression": regression,
        "probes": [{"target": name, "status": "healthy" if ok else "unverified",
                    "detail": re.sub(r"[^a-zA-Z0-9 /:,_-]", "", detail)[:160]}
                   for name, ok, detail in probes],
        "providers": providers,
        "notifications": telegram,
        "authority": "read-only; no push, merge, deploy, production write, or model calls",
    }


def build_telegram_text(report):
    lines = [
        "RUVO autonomous runner",
        "Branch: " + report["git"]["branch"] + " @" + report["git"]["head"][:12],
        "Regression: " + report["regression"]["status"]
        + (f" ({report['regression']['tests']} tests)" if report["regression"]["tests"] else ""),
        "Active tasks: " + (", ".join(report["continuation"]["active"]) or "none"),
        "Eligible NEXT: " + (", ".join(report["continuation"]["eligible"]) or "none"),
    ]
    lines += [f"{p['target']}: {p['status']}" for p in report["probes"]]
    lines.append("Dirty files: " + str(report["git"]["dirty_count"]))
    return "\n".join(lines)[:1900]


def should_notify(report, digest=False):
    if digest:
        return True
    if report["regression"]["status"] != "passed":
        return True
    return any(p["status"] != "healthy" for p in report["probes"])


def main():
    memory = read(ROOT)
    regression = run_regression()
    probes = [] if os.getenv("RUVO_RUNNER_SKIP_PROBES") == "1" else inspect_all()
    token = os.getenv("RUVO_TELEGRAM_BOT_TOKEN", "")
    chat = os.getenv("RUVO_TELEGRAM_CHAT_ID", "")
    telegram = {"configured": bool(token and chat), "attempted": False, "delivered": None}
    report = build_report(memory, regression, probes, git_snapshot(),
                          configured_providers(), telegram)
    if should_notify(report, os.getenv("RUVO_TELEGRAM_DIGEST") == "1"):
        telegram["attempted"] = True
        telegram["delivered"] = notify(build_telegram_text(report), token, chat) \
            if telegram["configured"] else False
    report_path = Path(os.getenv("RUVO_RUNNER_REPORT_FILE", "") or ROOT / "ruvo-autonomous-report.json")
    report_path.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(build_telegram_text(report))
    print("Telegram:", "delivered" if telegram["delivered"] else
          ("pending/not configured" if telegram["attempted"] else "not required"))
    print("Report:", report_path.name)
    return 0 if regression["status"] == "passed" else 1


if __name__ == "__main__":
    raise SystemExit(main())
