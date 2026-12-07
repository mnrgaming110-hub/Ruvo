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
        self.assertGreaterEqual(data["latest_build"], 2080)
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
        self.assertTrue(
            is_unreliable_photo_url("https://upload.wikimedia.org/wikipedia/commons/thumb/c/cb/Samosachutney.jpg/640px-Samosachutney.jpg")
        )
        self.assertTrue(
            is_unreliable_photo_url("https://farm7.static.flickr.com/6232/6308135468_07b9a92e81_b.jpg")
        )
        self.assertFalse(
            is_unreliable_photo_url("https://www.pastimahiyangana.lk/images/menu/kottu/chicken-kottu.webp")
        )

    def test_menu_items_replaces_broken_wikimedia_640px_urls(self):
        from sqlalchemy import create_engine
        from sqlalchemy.orm import sessionmaker

        from app.api.food import menu_items
        from app.database import Base
        from app.models.food import FoodItem
        from app.models.user import User

        engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(engine)
        Session = sessionmaker(bind=engine)
        db = Session()
        try:
            seller = User(
                id=14,
                full_name="Rider Menu",
                phone="rk0000000013",
                role="seller",
                is_active=True,
                is_phone_verified=True,
            )
            db.add(seller)
            db.flush()
            db.add_all(
                [
                    FoodItem(
                        id=268,
                        seller_id=14,
                        name="Curries · Chicken Curry · Full",
                        price=900,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=291,
                        seller_id=14,
                        name="Short Eats · Samosa · Standard",
                        price=150,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/c/cb/Samosachutney.jpg/640px-Samosachutney.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=292,
                        seller_id=14,
                        name="Kottu · Chicken Kottu · Full",
                        price=950,
                        photo="https://farm7.static.flickr.com/6232/6308135468_07b9a92e81_b.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=270,
                        seller_id=14,
                        name="Curries · Chicken Parts Curry · Full",
                        price=900,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=278,
                        seller_id=14,
                        name="Curries · Chicken Bone Devilled · Full",
                        price=1100,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=289,
                        seller_id=14,
                        name="Pittu, Rotti & Noodles · Beef Rotti · Standard",
                        price=450,
                        photo="https://www.mylankanfoodjournal.com/wp-content/uploads/2020/05/566E5143-9AD1-4554-B29E-581DA692318B-768x1024.jpeg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=293,
                        seller_id=14,
                        name="Pittu, Rotti & Noodles · Egg Rotti · Standard",
                        price=250,
                        photo="",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                ]
            )
            db.commit()

            items = {it["id"]: it["photo"] for it in menu_items(db)}
            for bad_id in (268, 270, 278, 289, 291, 292, 293):
                self.assertTrue(
                    items[bad_id].startswith("/static/dishes/"),
                    f"Expected self-hosted dish photo for {bad_id}, got {items[bad_id]}",
                )
                self.assertNotIn("/640px-", items[bad_id])
                self.assertNotIn("static.flickr.com", items[bad_id])
            self.assertEqual(items[291], "/static/dishes/samosa.jpg")
            self.assertEqual(items[278], "/static/dishes/devilled-chicken.webp")
            self.assertEqual(items[289], "/static/dishes/rotti.png")
            self.assertEqual(items[293], "/static/dishes/rotti.png")
        finally:
            db.close()
            engine.dispose()

    def test_self_hosted_static_dishes_served_and_canonical_dedup(self):
        from sqlalchemy import create_engine, select
        from sqlalchemy.orm import sessionmaker

        from app.api.food import MenuItemInput, menu_items, save_menu_item
        from app.database import Base
        from app.models.food import FoodItem
        from app.models.user import User
        from app.services.menu_importer import fallback_dish_photo

        # Self-hosted dish images are mounted and served HTTP 200
        resp = TestClient(app).get("/static/dishes/kotthu.webp")
        self.assertEqual(resp.status_code, 200)
        # Arbitrary unknown dish never returns blank placeholder
        self.assertTrue(fallback_dish_photo("Mystery Chef Platter", "Specials").startswith("/static/dishes/"))

        engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(engine)
        Session = sessionmaker(bind=engine)
        db = Session()
        try:
            seller = User(
                id=50,
                full_name="Dedup Rider Menu",
                phone="rk0000000050",
                role="seller",
                is_active=True,
                is_phone_verified=True,
            )
            db.add(seller)
            db.commit()

            # Write dedup: Chicken Kottu Normal -> Chicken Kotthu Normal upserts in place
            first = save_menu_item(
                db,
                MenuItemInput(
                    name="Kottu · Chicken Kottu · Normal",
                    price=850,
                    available=True,
                    pickup_address="10 Main Rd",
                ),
                seller_id=50,
                allow_missing_photo=True,
            )
            second = save_menu_item(
                db,
                MenuItemInput(
                    name="Kotthu · Chicken Kotthu · Normal",
                    price=900,
                    available=True,
                    pickup_address="10 Main Rd",
                ),
                seller_id=50,
                allow_missing_photo=True,
            )
            self.assertEqual(first["id"], second["id"])

            # Product tier preservation: Budget Chicken Kottu Normal stays a separate item
            budget = save_menu_item(
                db,
                MenuItemInput(
                    name="Kottu · Budget Chicken Kottu · Normal",
                    price=550,
                    available=True,
                    pickup_address="10 Main Rd",
                ),
                seller_id=50,
                allow_missing_photo=True,
            )
            self.assertNotEqual(first["id"], budget["id"])

            # Spelling dedup: Beef Roti -> Beef Rotti and Parota -> Parotta
            roti_1 = save_menu_item(
                db,
                MenuItemInput(name="Pittu, Rotti & Noodles · Beef Roti · Single serving", price=300, available=True, pickup_address="10 Main Rd"),
                seller_id=50,
                allow_missing_photo=True,
            )
            roti_2 = save_menu_item(
                db,
                MenuItemInput(name="Pittu, Rotti & Noodles · Beef Rotti · Single serving", price=320, available=True, pickup_address="10 Main Rd"),
                seller_id=50,
                allow_missing_photo=True,
            )
            self.assertEqual(roti_1["id"], roti_2["id"])

            # Read dedup: even if legacy duplicate rows exist in DB, menu_items collapses them
            db.add(
                FoodItem(
                    seller_id=50,
                    name="Kottu · Chicken Kottu · Normal",
                    price=990,
                    photo="/static/dishes/kotthu.webp",
                    available=True,
                    pickup_address="10 Main Rd",
                )
            )
            db.commit()
            raw_count = len(db.scalars(select(FoodItem).where(FoodItem.seller_id == 50)).all())
            self.assertEqual(raw_count, 4)
            public_items = [it for it in menu_items(db) if it["seller_id"] == 50]
            self.assertEqual(len(public_items), 3)
        finally:
            db.close()
            engine.dispose()

    def test_get_menu_exposes_authoritative_cutoff_return_at_and_updated_at(self):
        from datetime import datetime, time, timedelta, timezone
        from sqlalchemy import create_engine
        from sqlalchemy.orm import sessionmaker

        from app.api.food import get_menu
        from app.database import Base
        from app.models.driver_availability import DriverAvailability
        from app.models.food import DriverCatalogGrant, FoodItem
        from app.models.user import User

        engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(engine)
        Session = sessionmaker(bind=engine)
        db = Session()
        try:
            now = datetime.now(timezone.utc)
            s1 = User(id=21, full_name="Menu A", phone="rk0000000031", role="seller", is_active=True, is_phone_verified=True)
            s2 = User(id=22, full_name="Menu B", phone="rk0000000032", role="seller", is_active=True, is_phone_verified=True)
            d1 = User(id=31, full_name="Cutoff Rider", phone="94770000031", role="driver", is_active=True, is_phone_verified=True)
            d2 = User(id=32, full_name="Break Expired Rider", phone="94770000032", role="driver", is_active=True, is_phone_verified=True)
            db.add_all([s1, s2, d1, d2])
            db.flush()
            db.add_all([
                DriverCatalogGrant(driver_id=31, seller_id=21),
                DriverCatalogGrant(driver_id=32, seller_id=22),
                FoodItem(id=301, seller_id=21, name="Kottu · Chicken Kottu · Normal", price=800, photo="", available=True, pickup_address="12 Main Rd"),
                FoodItem(id=302, seller_id=22, name="Kottu · Egg Kottu · Normal", price=700, photo="", available=True, pickup_address="14 Main Rd"),
                DriverAvailability(
                    driver_id=31,
                    status="available",
                    order_cutoff_label="Dinner",
                    order_cutoff_at=now - timedelta(minutes=10),
                    working_days=[True] * 7,
                    start_time=time(8, 0),
                    end_time=time(22, 0),
                    updated_at=now,
                ),
                DriverAvailability(
                    driver_id=32,
                    status="break_time",
                    return_at=now - timedelta(minutes=5),
                    working_days=[True] * 7,
                    start_time=time(8, 0),
                    end_time=time(22, 0),
                    updated_at=now,
                ),
            ])
            db.commit()

            menu = get_menu(db=db)
            by_driver = {d["id"]: d for d in menu["drivers"]}
            self.assertEqual(by_driver[31]["availability"], "unavailable")
            self.assertIsNotNone(by_driver[31]["order_cutoff_at"])
            self.assertIsNotNone(by_driver[31]["availability_updated_at"])
            self.assertEqual(by_driver[32]["availability"], "available")
            self.assertIsNone(by_driver[32]["return_at"])
            self.assertIsNotNone(by_driver[32]["availability_updated_at"])
        finally:
            db.close()
            engine.dispose()

    def test_driver_accept_claims_unassigned_order_and_blocks_second_rider(self):
        from fastapi import HTTPException
        from sqlalchemy import create_engine
        from sqlalchemy.orm import sessionmaker

        from app.api.food import (
            DriverStatusInput,
            OrderInput,
            OrderLineInput,
            create_food_order,
            update_driver_order_status,
        )
        from app.database import Base
        from app.models.food import DriverCatalogGrant, FoodItem, FoodOrder
        from app.models.user import User

        engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(engine)
        Session = sessionmaker(bind=engine)
        db = Session()
        try:
            seller = User(id=60, full_name="Shared Kitchen", phone="rk0000000060", role="seller", is_active=True, is_phone_verified=True)
            d1 = User(id=61, full_name="Rider One", phone="94770000061", role="driver", is_active=True, is_phone_verified=True)
            d2 = User(id=62, full_name="Rider Two", phone="94770000062", role="driver", is_active=True, is_phone_verified=True)
            cust = User(id=63, full_name="Customer", phone="94770000063", role="customer", is_active=True, is_phone_verified=True)
            db.add_all([seller, d1, d2, cust])
            db.flush()
            db.add_all([
                DriverCatalogGrant(driver_id=61, seller_id=60),
                DriverCatalogGrant(driver_id=62, seller_id=60),
                FoodItem(id=601, seller_id=60, name="Kottu · Chicken Kottu · Normal", price=850, photo="", available=True, pickup_address="10 Main Rd"),
            ])
            db.commit()

            created = create_food_order(
                data=OrderInput(
                    items=[OrderLineInput(id=601, quantity=1, price=850)],
                    address="No 5, Station Road",
                ),
                user=cust,
                db=db,
            )
            order_id = created["order"]["id"]

            # Rider 1 accepts the unassigned order -> must claim driver_id=61
            res = update_driver_order_status(
                order_id=order_id,
                data=DriverStatusInput(status="accepted"),
                user=d1,
                db=db,
            )
            self.assertEqual(res["status"], "accepted")
            order = db.get(FoodOrder, order_id)
            self.assertEqual(order.driver_id, 61)

            # Rider 2 must not be able to steal or update the claimed order
            with self.assertRaises(HTTPException) as ctx:
                update_driver_order_status(
                    order_id=order_id,
                    data=DriverStatusInput(status="ready"),
                    user=d2,
                    db=db,
                )
            self.assertEqual(ctx.exception.status_code, 404)

            # Rider 1 can complete delivery directly from accepted
            done = update_driver_order_status(
                order_id=order_id,
                data=DriverStatusInput(status="delivered"),
                user=d1,
                db=db,
            )
            self.assertEqual(done["status"], "delivered")
        finally:
            db.close()
            engine.dispose()

    def test_menu_scan_resizes_oversized_image_and_enforces_45s_timeout_and_errors(self):
        import base64
        import io
        from unittest.mock import MagicMock

        import httpx
        from fastapi import HTTPException
        from PIL import Image

        from app.api.menu_scan import _prepare_scan_photo, scan_menu_photo

        # Build an oversized 2400x1800 PNG image
        buf = io.BytesIO()
        Image.new("RGB", (2400, 1800), color=(240, 240, 240)).save(buf, format="PNG")
        oversized_uri = "data:image/png;base64," + base64.b64encode(buf.getvalue()).decode("ascii")

        resized_uri = _prepare_scan_photo(oversized_uri)
        self.assertTrue(resized_uri.startswith("data:image/jpeg;base64,"))
        resized_bytes = base64.b64decode(resized_uri.split(",", 1)[1])
        with Image.open(io.BytesIO(resized_bytes)) as resized_img:
            self.assertEqual(resized_img.format, "JPEG")
            self.assertLessEqual(max(resized_img.size), 1280)
            self.assertEqual(resized_img.size, (1280, 960))

        # Verify scan_menu_photo sends the resized <=1280px JPEG with explicit 45.0s timeout
        captured = {}

        def fake_post(url, *, headers=None, json=None, timeout=None):
            captured["url"] = url
            captured["json"] = json
            captured["timeout"] = timeout
            resp = MagicMock()
            resp.raise_for_status.return_value = None
            resp.json.return_value = {
                "status": "completed",
                "output": [
                    {
                        "type": "message",
                        "content": [
                            {
                                "type": "output_text",
                                "text": '{"items":[{"category":"Kottu","dish":"Chicken Kottu","portion":"Full","price":950,"confidence":"high"}]}',
                            }
                        ],
                    }
                ],
            }
            return resp

        with patch("app.api.menu_scan.httpx.post", side_effect=fake_post), patch(
            "app.api.menu_scan.fill_missing_photos_online"
        ):
            result = scan_menu_photo(oversized_uri, "test-key", "gpt-4.1-mini")

        self.assertEqual(len(result.items), 1)
        sent_url = captured["json"]["input"][0]["content"][0]["image_url"]
        self.assertTrue(sent_url.startswith("data:image/jpeg;base64,"))
        sent_bytes = base64.b64decode(sent_url.split(",", 1)[1])
        with Image.open(io.BytesIO(sent_bytes)) as sent_img:
            self.assertLessEqual(max(sent_img.size), 1280)
        timeout_arg = captured["timeout"]
        self.assertIsInstance(timeout_arg, httpx.Timeout)
        self.assertEqual(timeout_arg.read, 45.0)

        # TimeoutException -> HTTP 504 with clear actionable detail
        with patch(
            "app.api.menu_scan.httpx.post",
            side_effect=httpx.ReadTimeout("timed out"),
        ):
            with self.assertRaises(HTTPException) as timeout_ctx:
                scan_menu_photo(resized_uri, "test-key", "gpt-4.1-mini")
        self.assertEqual(timeout_ctx.exception.status_code, 504)
        self.assertIn("timed out", timeout_ctx.exception.detail.lower())

        # Network/upstream error -> HTTP 502 with clear actionable detail
        with patch(
            "app.api.menu_scan.httpx.post",
            side_effect=httpx.ConnectError("network down"),
        ):
            with self.assertRaises(HTTPException) as err_ctx:
                scan_menu_photo(resized_uri, "test-key", "gpt-4.1-mini")
        self.assertEqual(err_ctx.exception.status_code, 502)
        self.assertIn("could not read", err_ctx.exception.detail.lower())


if __name__ == "__main__":
    unittest.main()
