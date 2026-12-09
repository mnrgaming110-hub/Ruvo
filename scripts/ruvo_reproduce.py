"""Bounded independent reproduction of failed checks; never execute model output."""
from concurrent.futures import ThreadPoolExecutor
from ruvo_engineering_evidence import CHECKS, collect_engineering

def reproduce(engineering, execute=collect_engineering):
    pending = {name for name in CHECKS if engineering.get(name) in ("failed", "unverified")}
    if not pending:
        return []
    try:
        observed = execute()
    except (OSError, RuntimeError):
        observed = {}
    return [{"check": name, "initial": engineering[name],
             "reproduction": observed.get(name, "unverified"),
             "action": "investigate confirmed failure" if observed.get(name) == "failed" else "retain for review",
             "repair_verified": False}
            for name in sorted(pending)]
