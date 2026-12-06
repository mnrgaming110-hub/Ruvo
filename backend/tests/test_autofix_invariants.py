import math
import unittest
from unittest.mock import patch

from fastapi import HTTPException
from pydantic import ValidationError
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.food import (
    DriverStatusInput,
    OrderInput,
    PendingOrderChange,
    _short_dish_label,
    change_pending_order,
    create_food_order,
    update_driver_order_status,
)
from app.database import Base
from app.models.food import DriverCatalogGrant, FoodItem, FoodOrder, FoodOrderLine
from app.models.food_deleted import DeletedFoodItem
from app.models.user import User


class AutofixInvariantsTests(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(self.engine)
        self.Session = sessionmaker(bind=self.engine)

    def tearDown(self):
        self.engine.dispose()

    def _seed_users_and_item(self, db):
        customer = User(
            full_name="Customer One",
            phone="94770000001",
            role="customer",
            is_active=True,
            is_phone_verified=True,
        )
        seller = User(
            full_name="RUVO Kitchen",
            phone="94770000002",
            role="seller",
            is_active=True,
            is_phone_verified=True,
        )
        rider_a = User(
            full_name="Rider Alpha",
            phone="94770000003",
            role="driver",
            is_active=True,
            is_phone_verified=True,
        )
        rider_b = User(
            full_name="Rider Beta",
            phone="94770000004",
            role="driver",
            is_active=True,
            is_phone_verified=True,
        )
        db.add_all([customer, seller, rider_a, rider_b])
        db.flush()
        db.add_all([
            DriverCatalogGrant(driver_id=rider_a.id, seller_id=seller.id),
            DriverCatalogGrant(driver_id=rider_b.id, seller_id=seller.id),
        ])
        item = FoodItem(
            seller_id=seller.id,
            name="Fried Rice · Chicken Fried Rice · Single serving",
            price=950,
            photo="",
            available=True,
            pickup_address="12 Main Street, Colombo",
        )
        db.add(item)
        db.commit()
        return customer, seller, rider_a, rider_b, item

    def test_rider_accepting_unassigned_order_claims_ownership_and_blocks_stealing(self):
        with self.Session() as db:
            customer, seller, rider_a, rider_b, item = self._seed_users_and_item(db)
            order = FoodOrder(
                customer_id=customer.id,
                driver_id=None,
                seller_id=seller.id,
                address="45 Lake Road",
                pickup_address=item.pickup_address,
                status="pending",
                lines=[
                    FoodOrderLine(
                        item_id=item.id,
                        name=item.name,
                        price=item.price,
                        quantity=1,
                    )
                ],
            )
            db.add(order)
            db.commit()

            res = update_driver_order_status(
                order.id, DriverStatusInput(status="accepted"), rider_a, db
            )
            self.assertTrue(res["success"])
            db.refresh(order)
            self.assertEqual(order.driver_id, rider_a.id)
            self.assertEqual(order.status, "accepted")

            # Another rider cannot steal or mutate the claimed order
            with self.assertRaises(HTTPException) as ctx:
                update_driver_order_status(
                    order.id, DriverStatusInput(status="ready"), rider_b, db
                )
            self.assertEqual(ctx.exception.status_code, 404)

            # Claiming rider can complete delivery cleanly
            done = update_driver_order_status(
                order.id, DriverStatusInput(status="delivered"), rider_a, db
            )
            self.assertEqual(done["status"], "delivered")

    def test_new_order_push_uses_human_dish_name_not_portion_suffix(self):
        with self.Session() as db:
            customer, _, rider_a, _, item = self._seed_users_and_item(db)
            captured = {}

            def fake_notify(**kwargs):
                captured.update(kwargs)

            with patch("app.services.fcm_push.notify_new_order", side_effect=fake_notify):
                create_food_order(
                    OrderInput(
                        driver_id=rider_a.id,
                        items=[{"id": item.id, "quantity": 2, "price": 950}],
                        address="45 Lake Road",
                    ),
                    customer,
                    db,
                )

            self.assertEqual(captured["summary"], "2x Chicken Fried Rice")
            self.assertNotIn("Single serving", captured["summary"])
            self.assertEqual(_short_dish_label("Kottu · Cheese Kottu · Full"), "Cheese Kottu (Full)")

    def test_change_pending_order_blocks_increase_on_soft_deleted_dish(self):
        with self.Session() as db:
            customer, seller, _, _, item = self._seed_users_and_item(db)
            order = FoodOrder(
                customer_id=customer.id,
                seller_id=seller.id,
                address="45 Lake Road",
                pickup_address=item.pickup_address,
                status="pending",
                lines=[
                    FoodOrderLine(
                        item_id=item.id,
                        name=item.name,
                        price=item.price,
                        quantity=1,
                    )
                ],
            )
            db.add(order)
            db.flush()
            db.add(DeletedFoodItem(item_id=item.id))
            db.commit()

            with self.assertRaises(HTTPException) as ctx:
                change_pending_order(
                    order.id,
                    PendingOrderChange(quantities={item.id: 2}),
                    customer,
                    db,
                )
            self.assertEqual(ctx.exception.status_code, 409)

    def test_order_input_rejects_nan_and_infinite_coordinates(self):
        with self.assertRaises(ValidationError):
            OrderInput(
                items=[{"id": 1, "quantity": 1}],
                address="12 Main Road",
                latitude=math.nan,
                longitude=79.8612,
            )
        with self.assertRaises(ValidationError):
            OrderInput(
                items=[{"id": 1, "quantity": 1}],
                address="12 Main Road",
                latitude=6.9271,
                longitude=math.inf,
            )


if __name__ == "__main__":
    unittest.main()
