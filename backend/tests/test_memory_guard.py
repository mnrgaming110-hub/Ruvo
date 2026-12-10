import asyncio
from types import SimpleNamespace
from fastapi import FastAPI
from fastapi.testclient import TestClient
from app.services.memory_guard import MemoryGuard, memory_percent


def settings(**kwargs):
    defaults = dict(memory_guard_enabled=True, memory_guard_max_inflight=4,
                    memory_guard_heavy_inflight=1, memory_guard_warn_percent=75,
                    memory_guard_critical_percent=90)
    return SimpleNamespace(**(defaults | kwargs))


def test_cgroup_v2_and_unknown(tmp_path):
    (tmp_path / "memory.current").write_text("75")
    (tmp_path / "memory.max").write_text("100")
    assert memory_percent(tmp_path) == 75
    (tmp_path / "memory.max").write_text("max")
    assert memory_percent(tmp_path) is None


def test_guard_preserves_core_and_health_under_pressure():
    app = FastAPI()
    for path in ("/health", "/health/db", "/api/food/orders", "/api/food/photo"):
        app.add_api_route(path, lambda: {"ok": True}, methods=["GET"])
    for usage in (76, 95, None):
        with TestClient(MemoryGuard(app, settings(), sample=lambda: usage)) as client:
            assert client.get("/health").status_code == 200
            assert client.get("/health/db").status_code == 200
            assert client.get("/api/food/orders").status_code == 200
            r = client.get("/api/food/photo")
            assert r.status_code == 429
            assert r.headers["Retry-After"] == "15"


def test_hysteresis_and_recovery():
    values = iter([95, 74, 69])
    times = iter([1, 2, 3])
    guard = MemoryGuard(None, settings(), sample=lambda: next(values), clock=lambda: next(times))
    for expected in ("critical", "warning", "normal"):
        guard.refresh()
        assert guard.level == expected


def test_slots_release_even_on_exception():
    async def bad(scope, receive, send):
        raise RuntimeError("test")
    async def run():
        guard = MemoryGuard(bad, settings(), sample=lambda: 30)
        try:
            await guard({"type": "http", "path": "/api/food/photo", "method": "GET"}, None, None)
        except RuntimeError:
            pass
        assert guard.inflight == guard.heavy == 0
    asyncio.run(run())


def test_disabled_preserves_old_behavior():
    app = FastAPI()
    app.add_api_route("/api/food/photo", lambda: {"ok": True}, methods=["GET"])
    with TestClient(MemoryGuard(app, settings(memory_guard_enabled=False),
                                sample=lambda: 99)) as client:
        assert client.get("/api/food/photo").status_code == 200
