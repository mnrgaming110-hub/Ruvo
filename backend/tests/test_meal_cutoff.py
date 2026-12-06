import unittest
from datetime import datetime, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.api.availability import OrderCutoffUpdate, update_driver_order_cutoff
from app.api.food import (
    CategoryAvailabilityInput,
    _effective_driver_status,
    set_driver_category_availability,
)
from app.database import Base
from app.models.driver_availability import DriverAvailability
from app.models.food import DriverCatalogGrant, FoodItem
from app.models.user import User


class MealCutoffAndCategoryTests(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(bind=self.engine)
        self.Session = sessionmaker(bind=self.engine, expire_on_commit=False)
        self.db = self.Session()
        self.driver = User(
            id=1,
            full_name="Husny",
            phone="94771234567",
            role="driver",
            is_phone_verified=True,
            is_active=True,
        )
        self.seller = User(
            id=2,
            full_name="Husny's Menu",
            phone="94770000001",
            role="seller",
            is_phone_verified=True,
            is_active=True,
        )
        self.db.add_all([self.driver, self.seller])
        self.db.commit()
        self.db.refresh(self.driver)
        self.db.refresh(self.seller)
        self.db.add(DriverCatalogGrant(driver_id=self.driver.id, seller_id=self.seller.id))
        self.db.commit()

    def tearDown(self) -> None:
        self.db.close()
        self.engine.dispose()

    def test_order_cutoff_auto_closes_when_expired(self) -> None:
        now = datetime.now(timezone.utc)
        # Future cutoff -> stays available
        st_open, _ = _effective_driver_status("available", None, now, now + timedelta(minutes=30))
        self.assertEqual(st_open, "available")
        # Passed cutoff -> automatically becomes unavailable
        st_closed, _ = _effective_driver_status("available", None, now, now - timedelta(seconds=1))
        self.assertEqual(st_closed, "unavailable")

    def test_update_driver_cutoff_sets_rejects_past_and_clears(self) -> None:
        now = datetime.now(timezone.utc)
        with self.assertRaises(HTTPException) as ctx:
            update_driver_order_cutoff(
                OrderCutoffUpdate(label="Lunch", cutoff_at=now - timedelta(minutes=5)),
                driver=self.driver,
                db=self.db,
            )
        self.assertEqual(ctx.exception.status_code, 400)

        res = update_driver_order_cutoff(
            OrderCutoffUpdate(label="Dinner", cutoff_at=now + timedelta(hours=2)),
            driver=self.driver,
            db=self.db,
        )
        self.assertEqual(res["status"], "available")
        self.assertEqual(res["order_cutoff_label"], "Dinner")
        self.assertIsNotNone(res["order_cutoff_at"])

        cleared = update_driver_order_cutoff(
            OrderCutoffUpdate(label=None, cutoff_at=None),
            driver=self.driver,
            db=self.db,
        )
        self.assertIsNone(cleared["order_cutoff_label"])
        self.assertIsNone(cleared["order_cutoff_at"])

    def test_bulk_category_availability_toggles_only_target_category(self) -> None:
        self.db.add_all(
            [
                FoodItem(
                    seller_id=self.seller.id,
                    name="Breakfast · String Hoppers · Normal",
                    price=230,
                    photo="",
                    available=True,
                    pickup_address="Main St",
                ),
                FoodItem(
                    seller_id=self.seller.id,
                    name="Breakfast · Egg Hopper · Single serving",
                    price=100,
                    photo="",
                    available=True,
                    pickup_address="Main St",
                ),
                FoodItem(
                    seller_id=self.seller.id,
                    name="Kotthu · Chicken Kottu · Normal",
                    price=700,
                    photo="",
                    available=True,
                    pickup_address="Main St",
                ),
            ]
        )
        self.db.commit()

        res = set_driver_category_availability(
            CategoryAvailabilityInput(category="Breakfast", available=False),
            user=self.driver,
            db=self.db,
        )
        self.assertEqual(res["updated"], 2)

        items = {i.name: i.available for i in self.db.query(FoodItem).all()}
        self.assertFalse(items["Breakfast · String Hoppers · Normal"])
        self.assertFalse(items["Breakfast · Egg Hopper · Single serving"])
        self.assertTrue(items["Kotthu · Chicken Kottu · Normal"])

    def test_auto_repeating_daily_cutoffs_pick_next_slot_and_auto_close(self) -> None:
        from app.api.availability import (
            DailyCutoffSlot,
            DailyCutoffsUpdate,
            SL_TZ,
            resolve_effective_cutoff,
            update_driver_daily_cutoffs,
        )

        res = update_driver_daily_cutoffs(
            DailyCutoffsUpdate(
                slots=[
                    DailyCutoffSlot(label="Breakfast", cutoff="08:30", enabled=False),
                    DailyCutoffSlot(label="Lunch", cutoff="12:00", enabled=True),
                    DailyCutoffSlot(label="Dinner", cutoff="18:00", enabled=True),
                ]
            ),
            driver=self.driver,
            db=self.db,
        )
        self.assertEqual(len(res["daily_cutoffs"]), 3)

        # At 10:00 AM SL time -> Lunch (12:00) is active
        t_morning = datetime(2026, 12, 6, 10, 0, tzinfo=SL_TZ).astimezone(timezone.utc)
        lbl, ct = resolve_effective_cutoff(None, None, res["daily_cutoffs"], t_morning)
        self.assertEqual(lbl, "Lunch")
        self.assertEqual(ct.astimezone(SL_TZ).hour, 12)
        self.assertEqual(_effective_driver_status("available", None, t_morning, ct)[0], "available")

        # At 2:00 PM SL time -> automatically advances to Dinner (18:00)
        t_afternoon = datetime(2026, 12, 6, 14, 0, tzinfo=SL_TZ).astimezone(timezone.utc)
        lbl2, ct2 = resolve_effective_cutoff(None, None, res["daily_cutoffs"], t_afternoon)
        self.assertEqual(lbl2, "Dinner")
        self.assertEqual(ct2.astimezone(SL_TZ).hour, 18)
        self.assertEqual(_effective_driver_status("available", None, t_afternoon, ct2)[0], "available")

        # At 7:00 PM SL time (past last slot 18:00) -> auto-closes until tomorrow
        t_night = datetime(2026, 12, 6, 19, 0, tzinfo=SL_TZ).astimezone(timezone.utc)
        lbl3, ct3 = resolve_effective_cutoff(None, None, res["daily_cutoffs"], t_night)
        self.assertEqual(lbl3, "Dinner")
        self.assertEqual(_effective_driver_status("available", None, t_night, ct3)[0], "unavailable")


if __name__ == "__main__":
    unittest.main()
