"""Collect deterministic regression evidence without exporting logs or secrets."""
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CHECKS = {
    "safety_regression": ("-m", "unittest", "discover", "-s", "scripts", "-p", "test_ruvo_*.py"),
    "version_guard": ("scripts/ruvo_version_guard.py", "--self-test"),
}

def collect_engineering(run=subprocess.run):
    results = {}
    for name, args in CHECKS.items():
        try:
            result = run([sys.executable, *args], cwd=ROOT, timeout=90,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         check=False)
            results[name] = "passed" if result.returncode == 0 else "failed"
        except (OSError, subprocess.TimeoutExpired):
            results[name] = "unverified"
    return results

def review_queue(engineering):
    return [{"check": name, "status": status, "action": "reproduce and investigate"}
            for name, status in engineering.items() if status != "passed"]
