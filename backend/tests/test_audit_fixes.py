import json
import unittest
from datetime import datetime, timezone
from unittest.mock import patch

from fastapi.testclient import TestClient
from pydantic import ValidationError

from app.api.availability import DailyCutoffSlot, resolve_effective_cutoff
from app.api.menu_scan import ScanInput
from app.main import app
from app.services.menu_importer import (
    canonical_offer_key,
    is_unreliable_photo_url,
    normalize_category_name,
)
from app.services.web_push import PREFIX, parse_subscription, queue_notifications


class _FakeStreamResponse:
    def __init__(self, status_code: int, headers: dict[str, str], body: bytes):
        self.status_code = status_code
        self.headers = headers
        self._body = body

    async def __aenter__(self):
        return self

    async def __aexit__(self, exc_type, exc, tb):
        return False

    async def aiter_bytes(self, chunk_size: int = 32768):
        if self._body:
            yield self._body


class _FakeAsyncClient:
    def __init__(self, response: _FakeStreamResponse):
        self._response = response
        self.is_closed = False

    def stream(self, method: str, url: str, headers=None):
        return self._response


class AuditFixesTest(unittest.TestCase):
    def test_photo_proxy_blocks_svg_xss(self):
        svg_resp = _FakeStreamResponse(
            200,
            {"content-type": "image/svg+xml"},
            b"<svg><script>alert(1)</script></svg>",
        )
        client = TestClient(app)
        with patch("app.api.food._get_photo_proxy_client", return_value=_FakeAsyncClient(svg_resp)):
            res = client.get("/api/food/photo?url=https://storage.googleapis.com/demo/evil.svg")
        self.assertEqual(res.status_code, 415)

    def test_photo_proxy_sets_sandbox_and_nosniff_on_png(self):
        png_bytes = b"\x89PNG\r\n\x1a\n" + b"\x00" * 16
        png_resp = _FakeStreamResponse(
            200,
            {"content-type": "image/png", "content-length": str(len(png_bytes))},
            png_bytes,
        )
        client = TestClient(app)
        with patch("app.api.food._get_photo_proxy_client", return_value=_FakeAsyncClient(png_resp)):
            res = client.get("/api/food/photo?url=https://cdn.pixabay.com/photo/demo.png")
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.headers.get("x-content-type-options"), "nosniff")
        self.assertIn("sandbox", res.headers.get("content-security-policy", ""))
        self.assertEqual(res.content, png_bytes)

    def test_web_push_accepts_chrome_wp_endpoint_and_preserves_copy(self):
        sub = {
            "endpoint": "https://fcm.googleapis.com/wp/dXNlci10b2tlbi12YWx1ZQ",
            "keys": {"p256dh": "B" + "A" * 86, "auth": "A" * 22},
        }
        parsed = parse_subscription(PREFIX + json.dumps(sub))
        self.assertEqual(parsed["endpoint"], sub["endpoint"])

        captured = []

        def fake_submit(fn, token, payload):
            captured.append(json.loads(payload))
            class _DummyFuture:
                def add_done_callback(self, cb):
                    cb(self)
            return _DummyFuture()

        with patch("app.services.web_push._pool.submit", side_effect=fake_submit):
            queue_notifications(
                [PREFIX + json.dumps(sub)],
                {"type": "order_issue", "order_id": "42"},
                title="Order #42 Cancelled",
                body="Kitchen ran out of Chicken Kottu.",
            )
        self.assertEqual(len(captured), 1)
        self.assertEqual(captured[0]["title"], "Order #42 Cancelled")
        self.assertEqual(captured[0]["body"], "Kitchen ran out of Chicken Kottu.")

    def test_canonical_offer_key_keeps_combo_and_piece_numbers(self):
        self.assertNotEqual(
            canonical_offer_key("Combos · Combo 1 · Combo"),
            canonical_offer_key("Combos · Combo 2 · Combo"),
        )
        self.assertNotEqual(
            canonical_offer_key("Parotta · 2 Parotta · Single serving"),
            canonical_offer_key("Parotta · 4 Parotta · Single serving"),
        )

    def test_scan_input_rejects_https_urls(self):
        with self.assertRaises(ValidationError):
            ScanInput(photo="https://cdn.pixabay.com/photo/menu.jpg")

    def test_daily_cutoff_slot_rejects_whitespace_and_handles_overnight(self):
        with self.assertRaises(ValidationError):
            DailyCutoffSlot(label="   ", cutoff="12:30", enabled=True)

        # 21:00 SL time = 15:30 UTC; slots 20:00 and 00:30 -> should roll to tomorrow 00:30 SL
        now_utc = datetime(2026, 12, 6, 15, 30, tzinfo=timezone.utc)
        slots = [
            {"label": "Dinner", "cutoff": "20:00", "enabled": True},
            {"label": "Late Night", "cutoff": "00:30", "enabled": True},
        ]
        label, cutoff_utc = resolve_effective_cutoff(None, None, slots, now_utc)
        self.assertEqual(label, "Late Night")
        self.assertIsNotNone(cutoff_utc)
        self.assertGreater(cutoff_utc, now_utc)

    def test_native_app_version_endpoint_available(self):
        client = TestClient(app)
        res = client.get("/api/app/version")
        self.assertEqual(res.status_code, 200)
        data = res.json()
        self.assertIn("latest_build", data)
        self.assertIn("web_version", data)

    def test_category_normalization_and_unreliable_photo_host_filter(self):
        self.assertEqual(normalize_category_name("Kotthu"), "Kottu")
        self.assertEqual(normalize_category_name("Dolphin Kotthu"), "Dolphin Kottu")
        self.assertEqual(normalize_category_name("Cheese Koththu"), "Cheese Kottu")
        self.assertEqual(normalize_category_name("Biriyani"), "Biryani")
        self.assertEqual(normalize_category_name("BBQ Grill Specials"), "BBQ Grill Specials")
        self.assertTrue(
            is_unreliable_photo_url("https://www.islandsmile.org/wp-content/uploads/2020/06/sri-lankan-chicken-curry.jpg")
        )
        self.assertTrue(
            is_unreliable_photo_url("https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg")
        )
        self.assertFalse(
            is_unreliable_photo_url("https://www.pastimahiyangana.lk/images/menu/kottu/chicken-kottu.webp")
        )


if __name__ == "__main__":
    unittest.main()
