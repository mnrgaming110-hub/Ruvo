"""External read-only checks; optional Telegram alerts, never restarts or reroutes."""
import json
import os
import re
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from ruvo_health_monitor import probe
from ruvo_incident_state import load, save, deliver

TARGETS = (
    ("Deplexo", "https://ruvo-staging.de.deplexo.com", True),
    ("Hostless probe", "https://ruvo-test.hostless.app", False),
)

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def inspect(target, check=probe, sleep=time.sleep):
    label, url, database = target
    checks = [("/health", "status", "healthy")]
    if database:
        checks.append(("/health/db", "database", "connected"))
    for attempt in range(3):
        results = [check(url, *item) for item in checks]
        if all(ok for ok, _ in results):
            return label, True, "healthy"
        if attempt < 2:
            sleep(15)
    return label, False, ", ".join(path + ": " + detail for (path, _, _), (_, detail) in zip(checks, results))

def notify(message, token, chat, opener=None):
    if not re.fullmatch(r"[0-9]+:[A-Za-z0-9_-]+", token) or not re.fullmatch(r"-?[0-9]+", chat):
        return False
    request = urllib.request.Request("https://api.telegram.org/bot" + token + "/sendMessage",
        data=json.dumps({"chat_id": chat, "text": message[:2000], "allow_paid_broadcast": False}).encode(),
        headers={"Content-Type": "application/json"}, method="POST")
    try:
        opener = opener or urllib.request.build_opener(NoRedirect()).open
        with opener(request, timeout=10) as response:
            result = json.loads(response.read(65536))
            return response.status == 200 and result.get("ok") is True
    except Exception:
        # Never log token-bearing URL or exception text.
        return False

def inspect_all(check=inspect):
    def guarded(target):
        try:
            return check(target)
        except Exception:
            return target[0], False, "probe execution unverified"
    with ThreadPoolExecutor(max_workers=2) as pool:
        return list(pool.map(guarded, TARGETS))

def main():
    results = inspect_all()
    lines = ["RUVO external incident check"] + [f"{name}: {detail}" for name, _, detail in results]
    print("\n".join(lines))
    failed = any(not ok for _, ok, _ in results)
    state_path = os.getenv("RUVO_INCIDENT_STATE_FILE", "")
    if state_path:
        token, chat = os.getenv("RUVO_TELEGRAM_BOT_TOKEN", ""), os.getenv("RUVO_TELEGRAM_CHAT_ID", "")
        try:
            state, delivered = deliver(load(state_path), results, lambda message: notify(message, token, chat))
            save(state_path, state)
            print("Incident state updated; notifications confirmed or not required" if delivered else "Incident notification pending")
            return int(failed or not delivered)
        except (OSError, ValueError):
            print("Incident state unavailable; review required")
            return 1
    if failed:
        token, chat = os.getenv("RUVO_TELEGRAM_BOT_TOKEN", ""), os.getenv("RUVO_TELEGRAM_CHAT_ID", "")
        print("Telegram alert delivered" if notify("\n".join(lines), token, chat) else "Telegram alert not configured or delivery failed")
    return int(failed)

if __name__ == "__main__":
    raise SystemExit(main())
