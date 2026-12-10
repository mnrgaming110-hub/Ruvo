"""Read-only provider authentication audit. Never print provider response bodies."""
import os
import json
import urllib.request
import urllib.error

BASE = "https://api.hostless.cloud/v1"
ROUTES = ("/api-keys/current", "/apps", "/apps/ruvo-test")

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def _inspect_once(path, token, opener=None, bearer=False):
    if path not in ROUTES:
        raise ValueError("Route not approved")
    if not token.startswith("hlk_") or any(c.isspace() for c in token):
        raise ValueError("Invalid credential format")
    request = urllib.request.Request(BASE + path, headers={"Authorization": ("Bearer " + token if bearer else token), "Accept": "application/json"}, method="GET")
    try:
        with (opener or urllib.request.build_opener(NoRedirect()).open)(request, timeout=15) as response:
            data = response.read(2000001)
            if len(data) > 2000000:
                return False, "response exceeds limit"
            json.loads(data)
            return response.status == 200, "HTTP " + str(response.status)
    except urllib.error.HTTPError as exc:
        # Categorize the response without logging arbitrary server text.
        reason = ""
        try:
            body = json.loads(exc.read(16384))
            message = str(body.get("message", "")).lower()
            if "missing required scope" in message:
                reason = " (missing scope)"
            elif "project" in message:
                reason = " (project access)"
            elif "expired" in message or "revoked" in message:
                reason = " (expired or revoked credential)"
        except (ValueError, AttributeError, OSError):
            pass
        return False, "HTTP " + str(exc.code) + reason
    except (OSError, ValueError):
        return False, "response unverified"

def inspect(path, token, opener=None):
    if token == "hlk_" or len(token) <= 12 and opener is None:
        raise ValueError("Credential appears incomplete")
    ok, detail = _inspect_once(path, token, opener)
    if not ok and detail.startswith(("HTTP 401", "HTTP 403")):
        retry_ok, retry_detail = _inspect_once(path, token, opener, bearer=True)
        return retry_ok, "raw: " + detail + "; bearer: " + retry_detail
    return ok, detail

def main():
    token = os.getenv("HOSTLESS_API_KEY", "")
    results = []
    for path in ROUTES:
        try:
            ok, detail = inspect(path, token)
        except ValueError:
            print("Credential or route validation failed")
            return 1
        print(path + ": " + detail)
        results.append(ok)
    print("No cloud mutations performed. Billing entitlement not verified.")
    return 0 if all(results) else 1

if __name__ == "__main__":
    raise SystemExit(main())
