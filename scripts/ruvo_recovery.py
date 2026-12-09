"""Fail-closed RUVO recovery: dry-run by default, never redeploy or stop."""
import argparse
import json
import os
import time
import urllib.request
from ruvo_health_monitor import probe

APP = "0b85623d-a46e-4aef-a29f-822c6bc4f165"
BASE = "https://ruvo-staging.de.deplexo.com"
API = "https://deplexo.com/user/api/v1/apps/" + APP


def healthy():
    return all(probe(BASE, path, key, expected)[0] for path, key, expected in (
        ("/health", "status", "healthy"),
        ("/health/db", "database", "connected"),
    ))


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def api(token, suffix="", method="GET"):
    req = urllib.request.Request(API + suffix, method=method,
        headers={"Authorization": "Bearer " + token, "Accept": "application/json",
                 "Content-Type": "application/json"},
        data=b"{}" if method == "POST" else None)
    with urllib.request.build_opener(NoRedirect()).open(req, timeout=15) as response:
        return json.loads(response.read(262145))


def state(token):
    data = api(token)
    app = data.get("app", data)
    if not isinstance(app, dict) or (app.get("id") or app.get("appId") or app.get("app_id")) != APP:
        raise ValueError("Unexpected application identity")
    return app.get("status")


def recover(check, get_state, start, sleep, apply=False):
    for attempt in range(3):
        if check():
            print("Healthy; no action")
            return 0
        if attempt < 2:
            sleep(15)
    current = get_state()
    if current != "stopped":
        print("No start: application is not confirmed stopped")
        return 1
    if not apply:
        print("Dry run: stopped application eligible for start")
        return 1
    if check() or get_state() != "stopped":
        print("State changed; no start")
        return 1
    try:
        start()
    except Exception:
        print("Start response uncertain; checking health without resubmitting")
    for _ in range(12):
        sleep(10)
        if check():
            print("Recovery verified")
            return 0
    print("Recovery unverified; human review required")
    return 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    token = os.environ.get("DEPLEXO_TOKEN", "").strip()
    if not token:
        print("Management credentials unavailable; monitoring only")
        return 0 if healthy() else 1
    try:
        return recover(healthy, lambda: state(token),
                       lambda: api(token, "/start", "POST"), time.sleep, args.apply)
    except Exception as exc:
        print("Recovery blocked:", type(exc).__name__)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
