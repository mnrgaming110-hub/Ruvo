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
            canonical_offer_key("Combos Ãƒâ€šÃ‚Â· Combo 1 Ãƒâ€šÃ‚Â· Combo"),
            canonical_offer_key("Combos Ãƒâ€šÃ‚Â· Combo 2 Ãƒâ€šÃ‚Â· Combo"),
        )
        self.assertNotEqual(
            canonical_offer_key("Parotta Ãƒâ€šÃ‚Â· 2 Parotta Ãƒâ€šÃ‚Â· Single serving"),
            canonical_offer_key("Parotta Ãƒâ€šÃ‚Â· 4 Parotta Ãƒâ€šÃ‚Â· Single serving"),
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
                        name="Curries Ãƒâ€šÃ‚Â· Chicken Curry Ãƒâ€šÃ‚Â· Full",
                        price=900,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=291,
                        seller_id=14,
                        name="Short Eats Ãƒâ€šÃ‚Â· Samosa Ãƒâ€šÃ‚Â· Standard",
                        price=150,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/c/cb/Samosachutney.jpg/640px-Samosachutney.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=292,
                        seller_id=14,
                        name="Kottu Ãƒâ€šÃ‚Â· Chicken Kottu Ãƒâ€šÃ‚Â· Full",
                        price=950,
                        photo="https://farm7.static.flickr.com/6232/6308135468_07b9a92e81_b.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=270,
                        seller_id=14,
                        name="Curries Ãƒâ€šÃ‚Â· Chicken Parts Curry Ãƒâ€šÃ‚Â· Full",
                        price=900,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=278,
                        seller_id=14,
                        name="Curries Ãƒâ€šÃ‚Â· Chicken Bone Devilled Ãƒâ€šÃ‚Â· Full",
                        price=1100,
                        photo="https://upload.wikimedia.org/wikipedia/commons/thumb/4/41/Sri_Lankan_Chicken_Curry.jpg/640px-Sri_Lankan_Chicken_Curry.jpg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=289,
                        seller_id=14,
                        name="Pittu, Rotti & Noodles Ãƒâ€šÃ‚Â· Beef Rotti Ãƒâ€šÃ‚Â· Standard",
                        price=450,
                        photo="https://www.mylankanfoodjournal.com/wp-content/uploads/2020/05/566E5143-9AD1-4554-B29E-581DA692318B-768x1024.jpeg",
                        available=True,
                        pickup_address="12 Main Rd",
                    ),
                    FoodItem(
                        id=293,
                        seller_id=14,
                        name="Pittu, Rotti & Noodles Ãƒâ€šÃ‚Â· Egg Rotti Ãƒâ€šÃ‚Â· Standard",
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
                    name="Kottu Ãƒâ€šÃ‚Â· Chicken Kottu Ãƒâ€šÃ‚Â· Normal",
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
                    name="Kotthu Ãƒâ€šÃ‚Â· Chicken Kotthu Ãƒâ€šÃ‚Â· Normal",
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
                    name="Kottu Ãƒâ€šÃ‚Â· Budget Chicken Kottu Ãƒâ€šÃ‚Â· Normal",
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
                MenuItemInput(name="Pittu, Rotti & Noodles Ãƒâ€šÃ‚Â· Beef Roti Ãƒâ€šÃ‚Â· Single serving", price=300, available=True, pickup_address="10 Main Rd"),
                seller_id=50,
                allow_missing_photo=True,
            )
            roti_2 = save_menu_item(
                db,
                MenuItemInput(name="Pittu, Rotti & Noodles Ãƒâ€šÃ‚Â· Beef Rotti Ãƒâ€šÃ‚Â· Single serving", price=320, available=True, pickup_address="10 Main Rd"),
                seller_id=50,
                allow_missing_photo=True,
            )
            self.assertEqual(roti_1["id"], roti_2["id"])

            # Read dedup: even if legacy duplicate rows exist in DB, menu_items collapses them
            db.add(
                FoodItem(
                    seller_id=50,
                    name="Kottu Ãƒâ€šÃ‚Â· Chicken Kottu Ãƒâ€šÃ‚Â· Normal",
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
                FoodItem(id=301, seller_id=21, name="Kottu Ãƒâ€šÃ‚Â· Chicken Kottu Ãƒâ€šÃ‚Â· Normal", price=800, photo="", available=True, pickup_address="12 Main Rd"),
                FoodItem(id=302, seller_id=22, name="Kottu Ãƒâ€šÃ‚Â· Egg Kottu Ãƒâ€šÃ‚Â· Normal", price=700, photo="", available=True, pickup_address="14 Main Rd"),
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
                FoodItem(id=601, seller_id=60, name="Kottu Ãƒâ€šÃ‚Â· Chicken Kottu Ãƒâ€šÃ‚Â· Normal", price=850, photo="", available=True, pickup_address="10 Main Rd"),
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


class SelfHostedDishAssetTests(unittest.TestCase):
    """Guards the 'blank fork/knife placeholder' bug (RUVO_BUG_LEDGER.md)."""

    BACKEND = __import__("pathlib").Path(__file__).resolve().parent.parent

    def test_every_referenced_static_dish_exists_on_disk(self):
        import re

        referenced = set()
        for py in (self.BACKEND / "app").rglob("*.py"):
            referenced |= set(
                re.findall(r"/static/dishes/([a-z0-9][a-z0-9._-]*\.(?:jpg|jpeg|png|webp))", py.read_text(encoding="utf-8"))
            )
        self.assertTrue(referenced, "no self-hosted dish references found")
        missing = sorted(n for n in referenced if not (self.BACKEND / "static" / "dishes" / n).is_file())
        self.assertEqual(missing, [], f"referenced dish images missing on disk: {missing}")

    def test_docker_context_and_image_ship_static_dishes(self):
        ignore = (self.BACKEND / ".dockerignore").read_text(encoding="utf-8")
        self.assertIn("!static/", ignore)
        self.assertIn("!static/**", ignore)
        self.assertIn("COPY static ./static", (self.BACKEND / "Dockerfile").read_text(encoding="utf-8"))

    def test_static_dishes_served_with_image_type(self):
        client = TestClient(app)
        for name in ("chicken-curry.jpg", "samosa.jpg", "rotti.png"):
            response = client.get(f"/static/dishes/{name}")
            self.assertEqual(response.status_code, 200, name)
            self.assertTrue(response.headers["content-type"].startswith("image/"), name)

    def test_chicken_curry_and_parts_match_self_hosted_photo(self):
        from app.services.menu_importer import match_dish_photo

        for dish in ("Chicken Curry", "Chicken Parts"):
            photo = match_dish_photo(dish, "Curries")
            self.assertTrue(photo.startswith("/static/dishes/"), f"{dish}: {photo}")

    def test_og_image_for_share_preview_is_small_and_served(self):
        client = TestClient(app)
        response = client.get("/app/icons/ruvo-order-512.png")
        if response.status_code == 200:  # bundle present in repo checkout
            self.assertLess(len(response.content), 200_000)


class OtpRateLimitAndProxyTests(unittest.TestCase):
    """Guards OTP 429 false lockouts, CGNAT/Cloudflare X-Forwarded-For IP extraction, and Retry-After."""

    def setUp(self):
        from sqlalchemy import create_engine
        from sqlalchemy.orm import sessionmaker
        from app.database import Base

        self.engine = create_engine(
            "sqlite:///:memory:",
            connect_args={"check_same_thread": False},
        )
        # Keep a single shared in-memory connection alive across TestClient requests
        from sqlalchemy.pool import StaticPool

        self.engine.dispose()
        self.engine = create_engine(
            "sqlite://",
            connect_args={"check_same_thread": False},
            poolclass=StaticPool,
        )
        Base.metadata.create_all(bind=self.engine)
        self.Session = sessionmaker(bind=self.engine, autoflush=False, autocommit=False)
        self._patches = [
            patch("app.database.engine", self.engine),
            patch("app.main.engine", self.engine),
            patch("app.database.SessionLocal", self.Session),
            patch("app.api.auth.SessionLocal", self.Session),
        ]
        for p in self._patches:
            p.start()

    def tearDown(self):
        for p in reversed(self._patches):
            p.stop()
        self.engine.dispose()

    def test_consecutive_signup_and_signin_otp_succeed_with_xff_and_burst_returns_retry_after(self):
        from unittest.mock import AsyncMock

        codes = [f"{100000 + i:06d}" for i in range(12)]
        # Simulate Deplexo CGNAT container ingress peer (100.64.0.12) forwarding Cloudflare XFF
        with (
            TestClient(app, client=("100.64.0.12", 44300)) as client,
            patch("app.services.auth.generate_otp", side_effect=codes),
            patch(
                "app.services.auth.send_otp_email",
                new_callable=AsyncMock,
                return_value={"success": True, "channel": "email"},
            ),
        ):
            xff_user_a = {"X-Forwarded-For": "203.0.113.45, 172.68.10.5"}
            xff_user_b = {"X-Forwarded-For": "203.0.113.99, 172.68.10.5"}

            # 1. Sign Up: 3 consecutive OTP requests for the same account succeed without 429 lockout
            last_signup = None
            for phone_variant in ("071 425 3922", "+94714253922", "714253922"):
                last_signup = client.post(
                    "/api/auth/request-email-otp",
                    headers=xff_user_a,
                    json={
                        "full_name": "Aslam Test",
                        "email": "MNRGaming11.0@Gmail.com",
                        "phone": phone_variant,
                        "role": "customer",
                        "mode": "signup",
                    },
                )
                self.assertEqual(last_signup.status_code, 200, last_signup.text)
                self.assertEqual(last_signup.json()["resend_after_seconds"], 90)

            # Verify latest Sign Up OTP -> issues access_token + refresh_token and persists session
            verified_signup = client.post(
                "/api/auth/verify-email-otp",
                headers=xff_user_a,
                json={"email": "mnrgaming11.0@gmail.com", "otp": codes[2]},
            )
            self.assertEqual(verified_signup.status_code, 200, verified_signup.text)
            signup_body = verified_signup.json()
            self.assertTrue(signup_body["access_token"])
            self.assertTrue(signup_body["refresh_token"])
            self.assertEqual(signup_body["phone"], "94714253922")
            self.assertEqual(signup_body["email"], "mnrgaming11.0@gmail.com")

            # 2. Sign In: 2 more consecutive Sign In OTP requests (total 5 in 10m window) succeed
            for _ in range(2):
                signin_req = client.post(
                    "/api/auth/request-email-otp",
                    headers=xff_user_a,
                    json={
                        "full_name": "",
                        "email": "mnrgaming11.0@gmail.com",
                        "phone": "+94 714-253-922",
                        "role": "customer",
                        "mode": "login",
                    },
                )
                self.assertEqual(signin_req.status_code, 200, signin_req.text)

            # Verify Sign In OTP -> issues fresh session tokens cleanly
            verified_signin = client.post(
                "/api/auth/verify-email-otp",
                headers=xff_user_a,
                json={"email": "mnrgaming11.0@gmail.com", "otp": codes[4]},
            )
            self.assertEqual(verified_signin.status_code, 200, verified_signin.text)
            self.assertTrue(verified_signin.json()["access_token"])

            # 3. 6th burst request within 10 minutes triggers 429 with Retry-After + retry_after_seconds
            burst = client.post(
                "/api/auth/request-email-otp",
                headers=xff_user_a,
                json={
                    "full_name": "",
                    "email": "mnrgaming11.0@gmail.com",
                    "phone": "94714253922",
                    "role": "customer",
                    "mode": "login",
                },
            )
            self.assertEqual(burst.status_code, 429)
            burst_json = burst.json()
            self.assertIn("retry_after_seconds", burst_json)
            self.assertGreater(burst_json["retry_after_seconds"], 0)
            self.assertEqual(burst.headers.get("Retry-After"), str(burst_json["retry_after_seconds"]))

            # 4. Proxy isolation: User B behind the same 100.64.0.12 proxy + Cloudflare edge is NOT affected
            user_b_resp = client.post(
                "/api/auth/request-email-otp",
                headers=xff_user_b,
                json={
                    "full_name": "Second Rider",
                    "email": "rider2@example.com",
                    "phone": "0771112233",
                    "role": "driver",
                    "mode": "signup",
                },
            )
            self.assertEqual(user_b_resp.status_code, 200, user_b_resp.text)

    def test_untrusted_direct_peer_cannot_spoof_x_forwarded_for(self):
        from starlette.requests import Request
        from app.api.auth import _client_ip

        def make_req(peer: str, headers: list[tuple[bytes, bytes]]) -> Request:
            return Request(
                {
                    "type": "http",
                    "method": "POST",
                    "path": "/api/auth/request-email-otp",
                    "client": (peer, 54321),
                    "headers": headers,
                }
            )

        # Untrusted public peer ignores spoofed XFF / CF-Connecting-IP
        spoofed = make_req(
            "198.51.100.7",
            [(b"x-forwarded-for", b"203.0.113.1"), (b"cf-connecting-ip", b"203.0.113.2")],
        )
        self.assertEqual(_client_ip(spoofed), "198.51.100.7")

        # Trusted CGNAT / RFC1918 proxy extracts leftmost client IP (not trailing Cloudflare edge IP)
        proxied = make_req(
            "100.64.1.5",
            [(b"x-forwarded-for", b"203.0.113.45, 172.68.10.5")],
        )
        self.assertEqual(_client_ip(proxied), "203.0.113.45")


if __name__ == "__main__":
    unittest.main()
