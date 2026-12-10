"""Conservative per-process admission control; no background tasks or paid scaling."""
from pathlib import Path
from time import monotonic
from starlette.responses import JSONResponse

HEAVY_PATHS = frozenset({
    "/api/food/driver/menu/scan",
    "/api/food/driver/menu/import-text",
    "/api/food/photo",
})
PROBE_PATHS = frozenset({"/health", "/health/db"})


def memory_percent(root=Path("/sys/fs/cgroup")):
    for current, limit in (
        ("memory.current", "memory.max"),
        ("memory/memory.usage_in_bytes", "memory/memory.limit_in_bytes"),
    ):
        try:
            used = int((root / current).read_text().strip())
            maximum = int((root / limit).read_text().strip())
            if 0 <= used and 0 < maximum < 2**60:
                return 100 * used / maximum
        except (OSError, ValueError):
            continue
    return None


class MemoryGuard:
    """Pure ASGI middleware: holds slots until the response has finished."""
    def __init__(self, app, settings, sample=memory_percent, clock=monotonic):
        self.app, self.settings = app, settings
        self.sample, self.clock = sample, clock
        self.inflight = self.heavy = 0
        self.last_sample = float("-inf")
        self.pressure = None
        self.level = "normal"

    def refresh(self):
        now = self.clock()
        if now - self.last_sample < 1:
            return
        self.last_sample = now
        self.pressure = self.sample()
        if self.pressure is None:
            self.level = "unknown"
        elif self.pressure >= self.settings.memory_guard_critical_percent:
            self.level = "critical"
        elif self.pressure >= self.settings.memory_guard_warn_percent:
            self.level = "warning"
        elif self.pressure < self.settings.memory_guard_warn_percent - 5:
            self.level = "normal"
        elif self.level == "critical":
            self.level = "warning"

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or not self.settings.memory_guard_enabled:
            return await self.app(scope, receive, send)
        path = scope["path"].rstrip("/") or "/"
        if scope["method"] == "GET" and path in PROBE_PATHS:
            return await self.app(scope, receive, send)
        self.refresh()
        heavy = path in HEAVY_PATHS
        limit = self.settings.memory_guard_max_inflight
        if self.level == "critical":
            limit = max(2, limit // 2)
        if self.inflight >= limit or (heavy and (
            self.level in {"warning", "critical", "unknown"}
            or self.heavy >= self.settings.memory_guard_heavy_inflight
        )):
            response = JSONResponse(
                {"success": False, "detail": "Server busy. Try again shortly."},
                status_code=429, headers={"Retry-After": "15", "Cache-Control": "no-store"},
            )
            return await response(scope, receive, send)
        # No await between admission and increment on the ASGI event loop.
        self.inflight += 1
        self.heavy += int(heavy)
        try:
            await self.app(scope, receive, send)
        finally:
            self.inflight -= 1
            self.heavy -= int(heavy)
