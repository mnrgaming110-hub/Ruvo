import unittest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.food import (
    OrderInput,
    OrderLineInput,
    PendingOrderChange,
    change_pending_order,
    create_food_order,
    get_food_orders,
)
from app.database import Base
from app.models.food import DriverCatalogGrant, FoodItem
from app.models.user import User


class OrderDriverIdSyncTests(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(self.engine)
        self.Session = sessionmaker(bind=self.engine)
        self.db = self.Session()

        self.customer = User(
            id=1,
            full_name="Customer",
            phone="94770000011",
            role="customer",
            is_active=True,
            is_phone_verified=True,
        )
        self.seller = User(
            id=2,
            full_name="Rider Menu",
            phone="rk0000000003",
            role="seller",
            is_active=True,
            is_phone_verified=True,
        )
        self.driver = User(
            id=3,
            full_name="Rider One",
            phone="94770000013",
            role="driver",
            is_active=True,
            is_phone_verified=True,
        )
        self.db.add_all([self.customer, self.seller, self.driver])
        self.db.flush()

        self.db.add(DriverCatalogGrant(driver_id=3, seller_id=2))
        self.item = FoodItem(
            id=10,
            seller_id=2,
            name="Kotthu · Chicken Kottu · Normal",
            price=850,
            photo="",
            available=True,
            pickup_address="12 Main Rd",
        )
        self.db.add(self.item)
        self.db.commit()

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def test_order_create_list_edit_cancel_preserve_driver_id(self):
        req_key = "order_key_driver_id_test_001"
        created = create_food_order(
            OrderInput(
                driver_id=3,
                items=[OrderLineInput(id=10, quantity=2, price=850)],
                address="45 Galle Rd",
                request_key=req_key,
            ),
            user=self.customer,
            db=self.db,
        )
        self.assertEqual(created["order"]["driver_id"], 3)
        order_id = created["order"]["id"]

        # Idempotent replay also includes driver_id
        replayed = create_food_order(
            OrderInput(
                driver_id=3,
                items=[OrderLineInput(id=10, quantity=2, price=850)],
                address="45 Galle Rd",
                request_key=req_key,
            ),
            user=self.customer,
            db=self.db,
        )
        self.assertEqual(replayed["order"]["driver_id"], 3)

        # GET /api/food/orders includes driver_id
        listed = get_food_orders(user=self.customer, db=self.db)
        self.assertEqual(listed["orders"][0]["driver_id"], 3)

        # Editing pending order preserves driver_id
        edited = change_pending_order(
            order_id=order_id,
            data=PendingOrderChange(quantities={10: 1}),
            user=self.customer,
            db=self.db,
        )
        self.assertEqual(edited["order"]["driver_id"], 3)
        self.assertEqual(edited["order"]["items"][0]["quantity"], 1)

        # Cancelling pending order (and idempotent re-cancel) preserves driver_id
        cancelled = change_pending_order(
            order_id=order_id,
            data=PendingOrderChange(cancel=True),
            user=self.customer,
            db=self.db,
        )
        self.assertEqual(cancelled["order"]["status"], "cancelled")
        self.assertEqual(cancelled["order"]["driver_id"], 3)

        re_cancelled = change_pending_order(
            order_id=order_id,
            data=PendingOrderChange(cancel=True),
            user=self.customer,
            db=self.db,
        )
        self.assertEqual(re_cancelled["order"]["driver_id"], 3)

    def test_unassigned_order_returns_null_driver_id(self):
        created = create_food_order(
            OrderInput(
                driver_id=None,
                items=[OrderLineInput(id=10, quantity=1, price=850)],
                address="45 Galle Rd",
            ),
            user=self.customer,
            db=self.db,
        )
        self.assertIn("driver_id", created["order"])
        self.assertIsNone(created["order"]["driver_id"])
