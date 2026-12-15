import os
import unittest
from unittest.mock import patch

os.environ.setdefault("DB_PASSWORD", "test-only-password")
os.environ.setdefault("JWT_SECRET", "test-only-jwt-secret")
os.environ.setdefault("OTP_SECRET", "test-only-otp-secret")

from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.database import Base
from app.main import app


class PrelaunchGrowthFeaturesTests(unittest.TestCase):
    def setUp(self) -> None:
        self.client = TestClient(app)

    def test_landing_page_html_and_json_content_negotiation(self) -> None:
        html_resp = self.client.get("/", headers={"Accept": "text/html,application/xhtml+xml"})
        self.assertEqual(html_resp.status_code, 200)
        self.assertIn("text/html", html_resp.headers["content-type"])
        body = html_resp.text
        self.assertIn('property="og:image"', body)
        self.assertIn("/static/og-banner.png", body)
        self.assertIn('name="twitter:card" content="summary_large_image"', body)
        self.assertIn('name="google-site-verification"', body)
        self.assertIn('"@type":"FAQPage"', body)
        self.assertIn("/app/order/", body)
        self.assertIn("/app/rider/", body)

        json_resp = self.client.get("/", headers={"Accept": "application/json"})
        self.assertEqual(json_resp.status_code, 200)
        self.assertTrue(json_resp.json()["success"])

    def test_og_banner_robots_and_sitemap(self) -> None:
        banner = self.client.get("/static/og-banner.png")
        self.assertEqual(banner.status_code, 200)
        self.assertIn("image/png", banner.headers["content-type"])

        robots = self.client.get("/robots.txt")
        self.assertEqual(robots.status_code, 200)
        self.assertIn("Disallow: /api/", robots.text)
        self.assertIn("Sitemap:", robots.text)

        sitemap = self.client.get("/sitemap.xml")
        self.assertEqual(sitemap.status_code, 200)
        self.assertIn("application/xml", sitemap.headers["content-type"])
        self.assertIn("<urlset", sitemap.text)
        self.assertIn("/app/order/", sitemap.text)
        self.assertIn("/app/rider/", sitemap.text)

        llms = self.client.get("/llms.txt")
        self.assertEqual(llms.status_code, 200)
        self.assertIn("text/plain", llms.headers["content-type"])
        self.assertIn("RUVO", llms.text)
        self.assertIn("Cash on Delivery", llms.text)

        privacy = self.client.get("/privacy")
        self.assertEqual(privacy.status_code, 200)
        self.assertIn("Privacy Policy", privacy.text)
        self.assertIn("Cash on Delivery", privacy.text)

        terms = self.client.get("/terms")
        self.assertEqual(terms.status_code, 200)
        self.assertIn("Terms of Service", terms.text)

        assetlinks = self.client.get("/.well-known/assetlinks.json")
        self.assertEqual(assetlinks.status_code, 200)
        al_data = assetlinks.json()
        self.assertIsInstance(al_data, list)
        pkgs = {entry["target"]["package_name"] for entry in al_data}
        self.assertEqual(
            pkgs,
            {
                "com.blackdelivery.black_delivery_app.customer",
                "com.blackdelivery.black_delivery_app.driver",
            },
        )
        for entry in al_data:
            self.assertTrue(entry["target"]["sha256_cert_fingerprints"])

    def test_preview_dinner_splits_unicode_middle_dot_cleanly(self) -> None:
        from app.api.food import _short_dish_label, preview_dinner

        p1 = preview_dinner("Husny", "Dolphin Kottu \u00b7 Beef Dolphin Kotthu \u00b7 Full")
        self.assertEqual(p1["category"], "Dolphin Kottu")
        self.assertEqual(p1["dish"], "Beef Dolphin Kotthu")
        self.assertEqual(p1["portion"], "Full")

        p2 = preview_dinner("Husny", "Hoppers \u00b7 Egg Hopper \u00b7 Standard")
        self.assertEqual(p2["category"], "Hoppers")
        self.assertEqual(p2["dish"], "Egg Hopper")
        self.assertEqual(p2["portion"], "Standard")
        self.assertEqual(_short_dish_label("Hoppers \u00b7 Egg Hopper \u00b7 Standard"), "Egg Hopper")
        self.assertEqual(
            _short_dish_label("Dolphin Kottu \u00b7 Beef Dolphin Kotthu \u00b7 Full"),
            "Beef Dolphin Kotthu (Full)",
        )

    def test_otp_resend_is_90_seconds_and_menu_cache_headers(self) -> None:
        from app.config import settings
        from app.api.food import invalidate_menu_cache

        self.assertEqual(settings.otp_resend_seconds, 90)
        mem_engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=mem_engine)
        Session = sessionmaker(bind=mem_engine)

        def override_db():
            db = Session()
            try:
                yield db
            finally:
                db.close()

        from app.api.delivery import get_db

        invalidate_menu_cache()
        app.dependency_overrides[get_db] = override_db
        try:
            resp = self.client.get("/api/food/menu")
            self.assertEqual(resp.status_code, 200)
            self.assertIn("max-age=15", resp.headers.get("cache-control", ""))
            self.assertIn("stale-while-revalidate=60", resp.headers.get("cache-control", ""))
        finally:
            app.dependency_overrides.pop(get_db, None)
            invalidate_menu_cache()

    def test_analytics_event_validation_and_summary_auth(self) -> None:
        mem_engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=mem_engine)
        Session = sessionmaker(bind=mem_engine)

        def override_db():
            db = Session()
            try:
                yield db
            finally:
                db.close()

        from app.api.delivery import get_db

        app.dependency_overrides[get_db] = override_db
        try:
            ok = self.client.post(
                "/api/analytics/event",
                json={"event_name": "page_view", "role": "landing", "path": "/"},
            )
            self.assertEqual(ok.status_code, 200)
            self.assertTrue(ok.json()["success"])

            bad = self.client.post(
                "/api/analytics/event",
                json={"event_name": "arbitrary_unlisted_event"},
            )
            self.assertEqual(bad.status_code, 422)

            unauth = self.client.get("/api/analytics/summary")
            self.assertEqual(unauth.status_code, 401)
        finally:
            app.dependency_overrides.pop(get_db, None)


if __name__ == "__main__":
    unittest.main()
