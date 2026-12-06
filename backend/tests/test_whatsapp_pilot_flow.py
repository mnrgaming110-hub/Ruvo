import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import Session
from sqlalchemy.pool import StaticPool

from app.api.delivery import get_db
from app.api.food import router as food_router
from app.api.whatsapp_pilot import router
from app.config import settings
from app.core.security import create_access_token
from app.database import Base
from app.models.food import DriverCatalogGrant, FoodItem
from app.models.user import User


class WhatsAppPilotFlowTests(unittest.TestCase):
    def test_guest_order_uses_listed_price_through_delivery(self):
        engine = create_engine(
            "sqlite://",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        self.addCleanup(engine.dispose)
        Base.metadata.create_all(engine)
        with Session(engine) as db:
            for user_id, role in ((13, "driver"), (14, "driver"), (15, "seller"), (16, "customer")):
                db.add(User(
                    id=user_id, full_name=f"Pilot {role} {user_id}",
                    phone=f"07700000{user_id}", role=role,
                    is_active=True, is_phone_verified=True,
                ))
            db.add(DriverCatalogGrant(driver_id=13, seller_id=15))
            db.add(FoodItem(
                id=7, seller_id=15, name="Test Fried Rice",
                price=730, photo="", available=True, pickup_address="Test Kitchen",
            ))
            db.commit()

        def test_db():
            with Session(engine) as db:
                yield db

        def auth(user_id, role="driver"):
            return {"Authorization": f"Bearer {create_access_token(user_id, role)}"}

        app = FastAPI()
        app.include_router(router)
        app.include_router(food_router)
        app.dependency_overrides[get_db] = test_db
        with patch.multiple(
            settings,
            app_env="development",
            whatsapp_pilot_driver_id=13,
            whatsapp_pilot_origin="http://localhost:8000",
            whatsapp_pilot_cutoff=None,
            whatsapp_pilot_pickup_stops=("Test Boarding Entrance",),
        ), TestClient(app) as client:
            menu = client.get("/pilot/api/menu/13").json()
            self.assertEqual(menu["items"][0]["price"], 730)
            checkout = client.post("/pilot/api/menu/13/requests", json={
                "name": "Test Customer",
                "pickup_stop": "Test Boarding Entrance",
                "items": [{"id": 7, "quantity": 1, "price": 730}],
            })
            self.assertEqual(checkout.status_code, 200)
            whatsapp = urlsplit(checkout.json()["whatsapp_url"])
            self.assertEqual(whatsapp.hostname, "wa.me")
            message = parse_qs(whatsapp.query)["text"][0]
            self.assertIn("Total: Rs. 730.", message)
            self.assertIn("Test Boarding Entrance", message)
            self.assertNotIn("pickup time", message)
            order_id = urlsplit(message.splitlines()[-1]).fragment
            private = "/pilot/api/delivery"
            self.assertEqual(client.post(private, json={"id": order_id}).status_code, 401)
            self.assertEqual(client.post(
                private, json={"id": order_id}, headers=auth(14)
            ).status_code, 404)

            status_url = f"/pilot/api/rider/requests/{order_id}/status"
            for status in ("accepted", "ready", "delivered"):
                response = client.post(status_url, json={"status": status}, headers=auth(13))
                self.assertEqual(response.status_code, 200, response.text)
                order = response.json()["order"]
                self.assertEqual(order["status"], status)
                self.assertEqual(order["subtotal"] + order["fee"], 730)
                self.assertNotIn("eta", order)

            native_menu = client.get("/api/food/menu").json()
            pilot_rider = next(row for row in native_menu["drivers"] if row["id"] == 13)
            self.assertEqual(pilot_rider["delivery_fee"], 0)
            order_data = {
                "driver_id": 13,
                "address": "Synthetic test address",
                "request_key": "ruvo-pilot-native-pricing-test",
                "items": [{"id": 7, "quantity": 1, "price": 730}],
            }
            customer = auth(16, "customer")
            stale = client.post(
                "/api/food/orders", json={**order_data, "quoted_delivery_fee": 250},
                headers=customer,
            )
            self.assertEqual(stale.status_code, 409)
            with patch("app.services.fcm_push.notify_new_order"):
                created = client.post(
                    "/api/food/orders", json={**order_data, "quoted_delivery_fee": 0},
                    headers=customer,
                )
            self.assertEqual(created.status_code, 200, created.text)
            regular = created.json()["order"]
            self.assertEqual(regular["total"] + regular["delivery_fee"], 730)
            self.assertEqual(regular["delivery_fee"], 0)
