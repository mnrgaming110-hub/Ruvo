"""Read-only provider authentication audit. Never print provider response bodies."""
import os
import json
import urllib.request
import urllib.error

BASE = "https://api.hostless.cloud/v1"
ROUTES = ("/apps", "/apps/ruvo-test")

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def inspect(path, token, opener=None):
    if path not in ROUTES:
        raise ValueError("Route not approved")
    if not token.startswith("hlk_") or any(c.isspace() for c in token):
        raise ValueError("Invalid credential format")
    request = urllib.request.Request(BASE + path, headers={"Authorization": token, "Accept": "application/json"}, method="GET")
    try:
        with (opener or urllib.request.build_opener(NoRedirect()).open)(request, timeout=15) as response:
            data = response.read(2000001)
            if len(data) > 2000000:
                return False, "response exceeds limit"
            json.loads(data)
            return response.status == 200, "HTTP " + str(response.status)
    except urllib.error.HTTPError as exc:
        return False, "HTTP " + str(exc.code)
    except (OSError, ValueError):
        return False, "response unverified"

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
