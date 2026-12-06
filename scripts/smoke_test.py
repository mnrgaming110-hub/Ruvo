#!/usr/bin/env python3
"""Post-deploy live smoke test for RUVO API (zero external dependencies)."""

import json
import sys
import urllib.error
import urllib.request

BASE_URL = (sys.argv[1] if len(sys.argv) > 1 else "https://ruvo-staging.de.deplexo.com").rstrip("/")
HEADERS = {"User-Agent": "RUVO-SmokeTest/1.0", "Accept": "application/json"}


def req(path: str, method: str = "GET", body: dict | None = None) -> tuple[int, dict]:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = dict(HEADERS)
    if data is not None:
        headers["Content-Type"] = "application/json"
    request = urllib.request.Request(f"{BASE_URL}{path}", data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=20) as resp:
            return resp.status, json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as err:
        raw = err.read().decode("utf-8", errors="replace")
        try:
            parsed = json.loads(raw)
        except Exception:
            raise AssertionError(f"{method} {path} returned non-JSON HTTP {err.code}: {raw[:160]}")
        return err.code, parsed


def main() -> int:
    print(f"Running RUVO live smoke test against {BASE_URL}")
    failures: list[str] = []

    def check(name: str, fn):
        try:
            detail = fn()
            print(f"[PASS] {name}: {detail}")
        except Exception as exc:
            print(f"[FAIL] {name}: {exc}")
            failures.append(f"{name}: {exc}")

    def test_health():
        status, data = req("/health")
        assert status == 200 and data.get("success") is True, f"bad health: {status} {data}"
        features = data.get("features")
        assert isinstance(features, dict) and "photo_scan" in features, f"missing features readiness: {data}"
        return f"healthy | features={features}"

    def test_health_db():
        status, data = req("/health/db")
        assert status == 200 and data.get("database") == "connected", f"bad db health: {status} {data}"
        return f"connected ({data.get('database_engine')})"

    def test_scan_auth_guard():
        status, data = req("/api/food/driver/menu/scan", method="POST", body={"photo": "data:image/jpeg;base64,/9j/4AAQ"})
        assert status == 401 and isinstance(data.get("detail"), str), f"expected 401 JSON, got {status} {data}"
        return "401 JSON auth guard OK"

    def test_menu_endpoint_json():
        status, data = req("/api/food/menu")
        assert status in (200, 401), f"unexpected status {status}: {data}"
        return f"HTTP {status} JSON OK"

    def test_menu_photo_urls_healthy():
        status, data = req("/api/food/menu")
        if status != 200:
            return "skipped (menu requires auth)"
        items = data.get("items") or []
        urls = sorted({
            (it.get("photo") or "").strip()
            for it in items
            if (it.get("photo") or "").strip().startswith("https://")
        })
        broken = []
        for u in urls:
            try:
                r = urllib.request.Request(u, headers={"User-Agent": "Mozilla/5.0"})
                with urllib.request.urlopen(r, timeout=8) as res:
                    ct = (res.headers.get("content-type") or "").lower()
                    if res.status != 200 or not ct.startswith("image/"):
                        broken.append(f"{res.status} {u}")
            except Exception as exc:
                broken.append(f"{type(exc).__name__} {u}")
        assert not broken, f"{len(broken)} broken photo URL(s): {broken[:3]}"
        return f"all {len(urls)} unique HTTPS dish photos returned HTTP 200 image/*"

    check("GET /health + feature readiness", test_health)
    check("GET /health/db (PostgreSQL)", test_health_db)
    check("POST /api/food/driver/menu/scan (auth & JSON)", test_scan_auth_guard)
    check("GET /api/food/menu (JSON)", test_menu_endpoint_json)
    check("Live menu photo URLs (0 broken)", test_menu_photo_urls_healthy)

    if failures:
        print(f"\nSMOKE TEST FAILED ({len(failures)} error(s))")
        return 1
    print("\nALL RUVO SMOKE TESTS PASSED")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
