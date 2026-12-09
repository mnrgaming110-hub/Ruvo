"""Bounded localhost-only QA HTTP workload; no mutations or external services."""
import concurrent.futures
import json
import time
import urllib.request
from collections import Counter

BASE = "http://127.0.0.1:18080"
def request(i):
    path = ["/health", "/health/db", "/api/food/menu"][i % 3]
    start = time.monotonic()
    with urllib.request.urlopen(BASE + path, timeout=20) as response:
        data = json.load(response)
        assert response.status == 200 and isinstance(data, dict)
        if path == "/health":
            assert data["status"] == "healthy"
        elif path == "/health/db":
            assert data["database"] == "connected"
        else:
            assert isinstance(data["items"], list)
    return path, time.monotonic() - start

if __name__ == "__main__":
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(request, range(90)))
    times = sorted(t for _, t in results)
    print("Workload counts:", dict(Counter(p for p, _ in results)))
    print(f"HTTP latency p95={times[85]:.3f}s max={times[-1]:.3f}s")
