"""Read-only RUVO external health probe; no automatic restart or deployment."""
import argparse
import json
import time
import urllib.error
import urllib.request


def probe(base, path, key, expected):
    try:
        request = urllib.request.Request(base.rstrip("/") + path, headers={"Accept": "application/json", "User-Agent": "RUVO-health-monitor/1"})
        with urllib.request.urlopen(request, timeout=10) as response:
            status = response.status
            data = json.loads(response.read(65537))
            return status == 200 and isinstance(data, dict) and data.get(key) == expected, f"HTTP {status}"
    except urllib.error.HTTPError as exc:
        return False, f"HTTP {exc.code}"
    except (OSError, ValueError) as exc:
        return False, type(exc).__name__


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="https://ruvo-staging.de.deplexo.com")
    args = parser.parse_args()
    checks = [("/health", "status", "healthy"), ("/health/db", "database", "connected")]
    for attempt in range(3):
        results = []
        for path, key, expected in checks:
            ok, detail = probe(args.base, path, key, expected)
            print(f"{path}: {detail}; {'healthy' if ok else 'unhealthy'}", flush=True)
            results.append(ok)
        if all(results):
            return 0
        if attempt < 2:
            time.sleep(15 * (attempt + 1))
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
