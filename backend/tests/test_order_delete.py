import unittest
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.food import (
    DeleteOrdersInput,
    delete_customer_orders,
    delete_driver_orders,
    get_driver_earnings,
    get_driver_history,
    get_food_orders,
)
from app.database import Base
from app.models.food import FoodOrder
from app.models.user import User


class OrderDeleteTests(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(self.engine)
        self.Session = sessionmaker(bind=self.engine)
        self.db = self.Session()

        self.customer = User(id=1, full_name="Customer", phone="94770000001", role="customer")
        self.seller = User(id=2, full_name="Kitchen", phone="94770000002", role="seller")
        self.driver = User(id=3, full_name="Rider", phone="94770000003", role="driver")
        self.db.add_all([self.customer, self.seller, self.driver])
        self.db.flush()

        self.o_delivered_1 = FoodOrder(
            id=101,
            customer_id=1,
            seller_id=2,
            driver_id=3,
            address="12 Galle Rd",
            pickup_address="Kitchen",
            status="delivered",
        )
        self.o_delivered_2 = FoodOrder(
            id=102,
            customer_id=1,
            seller_id=2,
            driver_id=3,
            address="14 Galle Rd",
            pickup_address="Kitchen",
            status="delivered",
        )
        self.o_cancelled = FoodOrder(
            id=103,
            customer_id=1,
            seller_id=2,
            driver_id=3,
            address="16 Galle Rd",
            pickup_address="Kitchen",
            status="cancelled",
        )
        self.o_active = FoodOrder(
            id=104,
            customer_id=1,
            seller_id=2,
            driver_id=3,
            address="18 Galle Rd",
            pickup_address="Kitchen",
            status="picked_up",
        )
        self.db.add_all(
            [self.o_delivered_1, self.o_delivered_2, self.o_cancelled, self.o_active]
        )
        self.db.commit()

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def test_customer_single_and_mark_all_delete_does_not_affect_rider(self):
        # Single mark delete on customer side
        res = delete_customer_orders(
            DeleteOrdersInput(order_ids=[101]), user=self.customer, db=self.db
        )
        self.assertEqual(res["deleted_ids"], [101])

        cust_ids = [o["id"] for o in get_food_orders(user=self.customer, db=self.db)["orders"]]
        self.assertNotIn(101, cust_ids)
        self.assertIn(102, cust_ids)
        self.assertIn(103, cust_ids)
        self.assertIn(104, cust_ids)

        # Rider still sees order 101 in history
        rider_ids = [o["id"] for o in get_driver_history(user=self.driver, db=self.db)["orders"]]
        self.assertEqual(set(rider_ids), {101, 102})

        # Mark all delete on customer side hides remaining completed/cancelled, keeps active 104
        res_all = delete_customer_orders(
            DeleteOrdersInput(delete_all=True), user=self.customer, db=self.db
        )
        self.assertEqual(set(res_all["deleted_ids"]), {102, 103})
        cust_ids_after = [o["id"] for o in get_food_orders(user=self.customer, db=self.db)["orders"]]
        self.assertEqual(cust_ids_after, [104])

    def test_rider_single_and_mark_all_delete_preserves_earnings(self):
        # Single delete on rider side
        res = delete_driver_orders(
            DeleteOrdersInput(order_ids=[101]), user=self.driver, db=self.db
        )
        self.assertEqual(res["deleted_ids"], [101])
        rider_ids = [o["id"] for o in get_driver_history(user=self.driver, db=self.db)["orders"]]
        self.assertEqual(rider_ids, [102])

        # Mark all delete on rider side
        res_all = delete_driver_orders(
            DeleteOrdersInput(delete_all=True), user=self.driver, db=self.db
        )
        self.assertIn(102, res_all["deleted_ids"])
        self.assertEqual(get_driver_history(user=self.driver, db=self.db)["orders"], [])

        # Earnings still include all delivered trips
        earnings = get_driver_earnings(user=self.driver, db=self.db)
        self.assertEqual(earnings["total_trips"], 2)
        self.assertEqual(earnings["total_earnings"], 500)


if __name__ == "__main__":
    unittest.main()
