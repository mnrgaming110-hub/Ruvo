import unittest
from datetime import datetime, time, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy import BigInteger, create_engine
from sqlalchemy.ext.compiler import compiles
from sqlalchemy.orm import sessionmaker


@compiles(BigInteger, "sqlite")
def _sqlite_bigint_as_int(type_, compiler, **kw):
    return "INTEGER"

from app.api.food import (
    DriverMenuItemInput,
    DriverUnavailableInput,
    OrderInput,
    OrderLineInput,
    create_food_order,
    get_driver_menu,
    get_food_orders,
    get_menu,
    report_driver_order_unavailable,
    save_driver_menu_item,
)
from app.database import Base
from app.models.driver_availability import DriverAvailability
from app.models.food import DriverCatalogGrant, FoodItem
from app.models.user import User


class RiderAvailabilityOrderBlockTests(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(self.engine)
        self.Session = sessionmaker(bind=self.engine)
        self.db = self.Session()

        self.customer = User(
            id=1,
            full_name="Customer",
            phone="94770000001",
            role="customer",
            is_active=True,
            is_phone_verified=True,
        )
        self.seller = User(
            id=2,
            full_name="Kitchen",
            phone="94770000002",
            role="seller",
            is_active=True,
            is_phone_verified=True,
        )
        self.driver = User(
            id=3,
            full_name="Hasny",
            phone="94770000003",
            role="driver",
            is_active=True,
            is_phone_verified=True,
        )
        self.db.add_all([self.customer, self.seller, self.driver])
        self.db.flush()

        self.item = FoodItem(
            id=10,
            seller_id=2,
            name="2 Parotta",
            price=400,
            pickup_address="Main St Kitchen",
            photo="preview/parotta.jpg",
            available=True,
        )
        self.grant = DriverCatalogGrant(driver_id=3, seller_id=2)
        self.avail = DriverAvailability(
            driver_id=3,
            status="available",
            start_time=time(9, 0),
            end_time=time(22, 0),
        )
        self.db.add_all([self.item, self.grant, self.avail])
        self.db.commit()

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def _order_input(self, *, driver_id: int | None = 3, key: str = "k1"):
        return OrderInput(
            request_key=f"test_order_req_key_{key}",
            driver_id=driver_id,
            items=[OrderLineInput(id=10, quantity=1, price=400)],
            address="12 Galle Rd, Colombo",
        )

    def test_blocks_unavailable_busy_and_break_rider(self):
        future = datetime.now(timezone.utc) + timedelta(hours=1)
        for status, ret in [
            ("unavailable", None),
            ("emergency_off", None),
            ("busy", None),
            ("break_time", future),
        ]:
            self.avail.status = status
            self.avail.return_at = ret
            self.db.commit()
            with self.assertRaises(HTTPException) as ctx:
                create_food_order(
                    self._order_input(driver_id=3, key=f"k-{status}"),
                    user=self.customer,
                    db=self.db,
                )
            self.assertEqual(ctx.exception.status_code, 409)

        # Also blocks when no driver_id is specified and ALL kitchen riders are offline
        self.avail.status = "emergency_off"
        self.avail.return_at = None
        self.db.commit()
        with self.assertRaises(HTTPException) as ctx:
            create_food_order(
                self._order_input(driver_id=None, key="k-all-off"),
                user=self.customer,
                db=self.db,
            )
        self.assertEqual(ctx.exception.status_code, 409)

    def test_allows_available_and_expired_break_rider(self):
        self.avail.status = "break_time"
        self.avail.return_at = datetime.now(timezone.utc) - timedelta(minutes=5)
        self.db.commit()
        res = create_food_order(
            self._order_input(driver_id=3, key="k-expired-break"),
            user=self.customer,
            db=self.db,
        )
        self.assertTrue(res["success"])

    def test_new_rider_auto_gets_catalog_and_dishes_appear_in_customer_menu(self):
        new_rider = User(
            id=99,
            full_name="Kamal",
            phone="94779999999",
            role="driver",
            is_active=True,
            is_phone_verified=True,
        )
        self.db.add(new_rider)
        self.db.commit()

        # New rider opens Menu tab -> auto-provisioned catalog immediately
        driver_menu = get_driver_menu(user=new_rider, db=self.db)
        self.assertEqual(len(driver_menu["sellers"]), 1)
        seller_id = driver_menu["sellers"][0]["id"]
        self.assertEqual(driver_menu["sellers"][0]["name"], "Kamal's Menu")

        # New rider adds a dish
        save_driver_menu_item(
            DriverMenuItemInput(
                seller_id=seller_id,
                name="Chicken Fried Rice",
                price=950,
                pickup_address="Kandy Road",
                available=True,
            ),
            user=new_rider,
            db=self.db,
        )

        # Both old and new customers immediately see Kamal + his dish in /api/food/menu
        public_menu = get_menu(db=self.db)
        kamal = next((d for d in public_menu["drivers"] if d["id"] == 99), None)
        self.assertIsNotNone(kamal)
        self.assertIn(seller_id, kamal["seller_ids"])
        self.assertTrue(
            any(
                i["name"] == "Chicken Fried Rice" and i["seller_id"] == seller_id
                for i in public_menu["items"]
            )
        )

    def test_rider_reports_finished_item_at_hotel_partial_and_full_cancel(self):
        item2 = FoodItem(
            id=11,
            seller_id=2,
            name="Pittu, rotti and noodles · Beef Rotti · Single serving",
            price=140,
            pickup_address="Main St Kitchen",
            photo="",
            available=True,
        )
        self.db.add(item2)
        self.db.commit()

        created = create_food_order(
            OrderInput(
                request_key="test_hotel_oos_partial_key_01",
                driver_id=3,
                items=[
                    OrderLineInput(id=10, quantity=1, price=400),
                    OrderLineInput(id=11, quantity=1, price=140),
                ],
                address="12 Galle Rd, Colombo",
            ),
            user=self.customer,
            db=self.db,
        )
        order_id = created["order"]["id"]

        # Rider goes to hotel: Beef Rotti is finished -> remove it & mark sold out
        partial = report_driver_order_unavailable(
            order_id=order_id,
            data=DriverUnavailableInput(remove_item_ids=[11], mark_sold_out=True),
            user=self.driver,
            db=self.db,
        )
        self.assertEqual(partial["status"], "pending")
        self.assertEqual(partial["order"]["total"], 400)
        self.assertIn("Beef Rotti", partial["rider_alert"])
        self.assertIn(11, partial["marked_sold_out"])
        self.assertFalse(self.db.get(FoodItem, 11).available)

        # Customer sees the exact alert & updated total
        cust_orders = get_food_orders(user=self.customer, db=self.db)["orders"]
        target = next(o for o in cust_orders if o["id"] == order_id)
        self.assertEqual(target["total"], 400)
        self.assertIn("Beef Rotti", target["rider_alert"])

        # Now cancel remaining item -> cancels whole order & alerts customer
        cancelled = report_driver_order_unavailable(
            order_id=order_id,
            data=DriverUnavailableInput(
                cancel_order=True, mark_sold_out=True, reason="Kitchen closed early"
            ),
            user=self.driver,
            db=self.db,
        )
        self.assertEqual(cancelled["status"], "cancelled")
        self.assertIn("Kitchen closed early", cancelled["rider_alert"])
        self.assertFalse(self.db.get(FoodItem, 10).available)
