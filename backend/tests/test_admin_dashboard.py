import os
import unittest
from unittest.mock import patch

os.environ.setdefault("DB_PASSWORD", "test-only-password")
os.environ.setdefault("JWT_SECRET", "test-only-jwt-secret")
os.environ.setdefault("OTP_SECRET", "test-only-otp-secret")

from fastapi.testclient import TestClient
from pydantic import SecretStr
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

import app.models  # noqa: F401
from app.api.delivery import get_db
from app.config import settings
from app.database import Base
from app.main import app
from app.models.food import FoodItem, FoodOrder, FoodOrderLine
from app.models.user import User


class AdminDashboardTests(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=self.engine)
        self.Session = sessionmaker(bind=self.engine)
        self.client = TestClient(app)

        def override_db():
            db = self.Session()
            try:
                yield db
            finally:
                db.close()

        app.dependency_overrides[get_db] = override_db

    def tearDown(self) -> None:
        app.dependency_overrides.pop(get_db, None)

    def test_admin_html_is_noindex_and_robots_disallows_admin(self) -> None:
        resp = self.client.get("/admin")
        self.assertEqual(resp.status_code, 200)
        self.assertIn("text/html", resp.headers["content-type"])
        self.assertIn("noindex", resp.headers.get("x-robots-tag", ""))
        self.assertIn("RUVO Owner", resp.text)

        robots = self.client.get("/robots.txt")
        self.assertIn("Disallow: /admin", robots.text)

    def test_admin_overview_enforces_key_and_computes_kpis(self) -> None:
        with self.Session() as db:
            cust = User(
                id=1, full_name="Nimal", phone="94771112222", role="customer",
                is_active=True, is_phone_verified=True,
            )
            rider = User(
                id=2, full_name="Husny", phone="94773334444", role="driver",
                is_active=True, is_phone_verified=True,
            )
            seller = User(
                id=3, full_name="Husny Kitchen", phone="rk0000000002", role="seller",
                is_active=True, is_phone_verified=True,
            )
            db.add_all([cust, rider, seller])
            db.flush()
            item = FoodItem(
                id=10, seller_id=3, name="Chicken Kotthu", price=1000,
                photo="/static/dishes/kotthu.webp", available=True, pickup_address="Main Rd",
            )
            db.add(item)
            db.flush()
            order = FoodOrder(
                id=100, customer_id=1, seller_id=3, driver_id=2,
                address="45 Lake Rd", pickup_address="Main Rd", status="delivered",
                lines=[FoodOrderLine(item_id=10, name="Chicken Kotthu", price=1000, quantity=2)],
            )
            db.add(order)
            db.commit()

        # 503 when unset
        with patch.object(settings, "admin_dashboard_key", SecretStr("")):
            r503 = self.client.get("/api/admin/overview")
            self.assertEqual(r503.status_code, 503)

        # 401 on wrong key, 200 on right key
        with patch.object(settings, "admin_dashboard_key", SecretStr("top-secret-key")):
            r401 = self.client.get("/api/admin/overview", headers={"X-Admin-Key": "wrong"})
            self.assertEqual(r401.status_code, 401)

            r200 = self.client.get("/api/admin/overview", headers={"X-Admin-Key": "top-secret-key"})
            self.assertEqual(r200.status_code, 200)
            body = r200.json()
            self.assertEqual(body["kpis"]["total_customers"], 1)
            self.assertEqual(body["kpis"]["active_riders"], 1)
            self.assertEqual(body["kpis"]["gmv_total_rs"], 2000)
            self.assertEqual(body["kpis"]["commission_4pct_total_rs"], 80)
            self.assertEqual(body["recent_orders"][0]["customer_phone"], "94771112222")
            self.assertEqual(body["top_dishes"][0]["name"], "Chicken Kotthu")
            self.assertEqual(len(body["daily_trend_14d"]), 14)
            self.assertEqual(body["rider_settlements"][0]["driver_id"], 2)
            self.assertEqual(body["rider_settlements"][0]["delivered_24h"], 1)
            self.assertEqual(body["rider_settlements"][0]["delivered_gmv_24h_rs"], 2000)
            self.assertEqual(body["rider_settlements"][0]["commission_4pct_24h_rs"], 80)
            self.assertEqual(body["rider_settlements"][0]["commission_4pct_total_rs"], 80)

            # Toggle rider active -> False -> True
            deact = self.client.post(
                "/api/admin/users/2/active",
                headers={"X-Admin-Key": "top-secret-key"},
                json={"is_active": False},
            )
            self.assertEqual(deact.status_code, 200)
            self.assertFalse(deact.json()["is_active"])

            react = self.client.post(
                "/api/admin/users/2/active",
                headers={"X-Admin-Key": "top-secret-key"},
                json={"is_active": True},
            )
            self.assertEqual(react.status_code, 200)
            self.assertTrue(react.json()["is_active"])

            # Cancel and reassign order
            cancel = self.client.post(
                "/api/admin/orders/100/action",
                headers={"X-Admin-Key": "top-secret-key"},
                json={"action": "cancel"},
            )
            self.assertEqual(cancel.status_code, 200)
            self.assertEqual(cancel.json()["status"], "cancelled")

            reassign = self.client.post(
                "/api/admin/orders/100/action",
                headers={"X-Admin-Key": "top-secret-key"},
                json={"action": "reassign", "driver_id": 2},
            )
            self.assertEqual(reassign.status_code, 200)
            self.assertEqual(reassign.json()["status"], "pending")
            self.assertEqual(reassign.json()["driver_id"], 2)


if __name__ == "__main__":
    unittest.main()
