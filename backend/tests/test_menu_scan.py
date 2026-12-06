import base64
import json
import unittest
from types import SimpleNamespace
from unittest.mock import MagicMock, patch

import httpx
from fastapi import HTTPException
from pydantic import SecretStr, ValidationError

from app.api.menu_scan import ScanInput, _scan_with_gemini, scan_deadlines, scan_price_list
from app.main import health


VALID_JPEG_DATA_URL = (
    "data:image/jpeg;base64,"
    + base64.b64encode(b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01\x00\x01\x00\x00\xff\xd9").decode()
)


class MenuScanTests(unittest.TestCase):
    def setUp(self):
        scan_deadlines.clear()

    def test_health_exposes_feature_readiness_booleans(self):
        payload = health()
        self.assertTrue(payload["success"])
        self.assertEqual(payload["status"], "healthy")
        features = payload.get("features")
        self.assertIsInstance(features, dict)
        for key in ("photo_scan", "email_otp", "fcm_push"):
            self.assertIn(key, features)
            self.assertIsInstance(features[key], bool)

    def test_scan_input_rejects_non_image_payload(self):
        with self.assertRaises(ValidationError):
            ScanInput(photo="data:image/jpeg;base64,not-a-jpeg")

    def test_gemini_scan_normalizes_portions_categories_and_confidence(self):
        fake_gemini_response = MagicMock()
        fake_gemini_response.raise_for_status.return_value = None
        fake_gemini_response.json.return_value = {
            "candidates": [
                {
                    "content": {
                        "parts": [
                            {
                                "text": json.dumps(
                                    {
                                        "items": [
                                            {
                                                "category": "Fried Rice",
                                                "dish": "Chicken Fried Rice",
                                                "portion": "Normal",
                                                "price": 730,
                                                "confidence": "high",
                                            },
                                            {
                                                "category": "Curries",
                                                "dish": "Chicken Curry",
                                                "portion": "Full",
                                                "price": 320,
                                                "confidence": "low",
                                            },
                                            {
                                                "category": "Curries",
                                                "dish": "Chicken Curry",
                                                "portion": "Half",
                                                "price": 160,
                                                "confidence": "high",
                                            },
                                        ]
                                    }
                                )
                            }
                        ]
                    }
                }
            ]
        }
        with patch("app.api.menu_scan.httpx.post", return_value=fake_gemini_response):
            result = _scan_with_gemini(VALID_JPEG_DATA_URL, "fake-key", "gemini-2.5-flash")
        self.assertEqual(len(result.items), 3)
        self.assertEqual(result.items[0].dish, "Chicken Fried Rice")
        self.assertEqual(result.items[0].price, 730)
        self.assertEqual(result.items[0].confidence, "high")
        self.assertEqual(result.items[1].portion, "Full")
        self.assertEqual(result.items[1].price, 320)
        self.assertEqual(result.items[1].confidence, "low")
        self.assertEqual(result.items[2].portion, "Half")
        self.assertEqual(result.items[2].price, 160)

    def test_gemini_scan_maps_429_rate_limit_cleanly(self):
        req = httpx.Request("POST", "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")
        resp = httpx.Response(429, request=req)
        with patch(
            "app.api.menu_scan.httpx.post",
            side_effect=httpx.HTTPStatusError("rate limited", request=req, response=resp),
        ):
            with self.assertRaises(HTTPException) as ctx:
                _scan_with_gemini(VALID_JPEG_DATA_URL, "fake-key", "gemini-2.5-flash")
        self.assertEqual(ctx.exception.status_code, 503)
        self.assertIn("Paste menu", ctx.exception.detail)

    def test_gemini_scan_skips_thought_parts_and_falls_back_on_404(self):
        req = httpx.Request("POST", "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.8-flash:generateContent")
        resp_404 = httpx.Response(404, request=req)
        ok_resp = MagicMock()
        ok_resp.raise_for_status.return_value = None
        ok_resp.json.return_value = {
            "candidates": [
                {
                    "content": {
                        "parts": [
                            {"thought": True, "text": "Let me think about this menu..."},
                            {
                                "text": json.dumps(
                                    {
                                        "items": [
                                            {
                                                "category": "Hoppers",
                                                "dish": "Egg Hopper",
                                                "portion": "Regular",
                                                "price": 130,
                                                "confidence": "high",
                                            }
                                        ]
                                    }
                                )
                            },
                        ]
                    }
                }
            ]
        }
        calls = []

        def fake_post(url, *args, **kwargs):
            calls.append(url)
            if len(calls) == 1:
                raise httpx.HTTPStatusError("not found", request=req, response=resp_404)
            return ok_resp

        with patch("app.api.menu_scan.httpx.post", side_effect=fake_post):
            result = _scan_with_gemini(VALID_JPEG_DATA_URL, "fake-key", "gemini-3.8-flash")
        self.assertEqual(len(calls), 2)
        self.assertIn("gemini-3.6-flash", calls[1])
        self.assertEqual(len(result.items), 1)
        self.assertEqual(result.items[0].dish, "Egg Hopper")
        self.assertEqual(result.items[0].price, 130)

    def test_offer_key_and_header_detection_match_variants(self):
        from datetime import datetime, timedelta, timezone
        from app.api.food import _resolve_offer_window
        from app.services.menu_importer import canonical_offer_key, detect_offer_header

        k1 = canonical_offer_key("Kotthu · Chicken Kotthu · Normal")
        k2 = canonical_offer_key("Chicken Kottu Normal")
        self.assertEqual(k1, k2)
        # Negative collision tests: product tiers MUST NEVER collide!
        k_budget = canonical_offer_key("Kotthu · Budget Chicken Kotthu · Normal")
        k_budget_reg = canonical_offer_key("Budget Chicken Kotthu")
        k_cheese = canonical_offer_key("Kotthu · Cheese Chicken Kotthu · Normal")
        k_rice_normal = canonical_offer_key("Fried Rice · Chicken Fried Rice · Normal")
        k_rice_budget = canonical_offer_key("Fried Rice · Chicken Budget Fried Rice · Normal")
        self.assertNotEqual(k1, k_budget)
        self.assertNotEqual(k1, k_budget_reg)
        self.assertNotEqual(k1, k_cheese)
        self.assertNotEqual(k_rice_normal, k_rice_budget)
        # Schedule validation: end <= start must raise 422
        now = datetime.now(timezone.utc)
        with self.assertRaises(HTTPException) as ctx:
            _resolve_offer_window(now + timedelta(hours=3), now + timedelta(hours=2), None)
        self.assertEqual(ctx.exception.status_code, 422)
        # Valid From -> Until window succeeds
        s, e = _resolve_offer_window(now + timedelta(hours=1), now + timedelta(hours=5), None)
        self.assertLess(s, e)

        is_offer, label = detect_offer_header("Foodie Lovers\nToday's Offer\nChicken Fried Rice Full Rs. 950/-")
        self.assertTrue(is_offer)
        self.assertEqual(label, "Today's Offer")
        is_spec, spec_label = detect_offer_header("MEAL MATE\nSpecial Foods Today\nChicken Kottu Normal - 730")
        self.assertTrue(is_spec)
        self.assertEqual(spec_label, "Special Today")

    def test_scan_endpoint_returns_503_when_no_ai_key_configured(self):
        fake_user = SimpleNamespace(id=77, role="driver")
        fake_db = MagicMock()
        with (
            patch("app.api.food.ensure_driver_catalog", return_value={1: "Test Kitchen"}),
            patch("app.api.food._db_photo_catalog", return_value=[]),
            patch("app.api.menu_scan.settings.gemini_api_key", SecretStr("")),
            patch("app.api.menu_scan.settings.openai_api_key", SecretStr("")),
        ):
            with self.assertRaises(HTTPException) as ctx:
                scan_price_list(ScanInput(photo=VALID_JPEG_DATA_URL), user=fake_user, db=fake_db)
        self.assertEqual(ctx.exception.status_code, 503)
        self.assertIn("GEMINI_API_KEY", ctx.exception.detail)


if __name__ == "__main__":
    unittest.main()
