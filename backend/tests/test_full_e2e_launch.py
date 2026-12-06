import asyncio
import unittest
from unittest.mock import AsyncMock, patch

from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker

from app.database import Base
from app.api.food import (
    DriverLocationInput,
    DriverMenuBulkInput,
    DriverMenuBulkItemInput,
    DriverMenuTextImportInput,
    DriverStatusInput,
    DriverUnavailableInput,
    OrderInput,
    OrderLineInput,
    OrderRatingInput,
    PendingOrderChange,
    MenuAvailabilityInput,
    bulk_save_driver_menu,
    change_pending_order,
    create_food_order,
    delete_all_driver_menu_items,
    get_driver_earnings,
    get_driver_history,
    get_driver_menu,
    get_driver_orders,
    get_food_orders,
    get_menu,
    get_order_location,
    import_driver_menu_text,
    rate_food_order,
    report_driver_order_unavailable,
    share_driver_location,
    update_driver_menu_availability,
    update_driver_order_status,
)
from app.models.email_auth import EmailOTPVerification
from app.models.user import User
from app.services.auth import request_email_otp, verify_email_otp
from app.services.sessions import revoke_session


class FullEndToEndLaunchTests(unittest.TestCase):
    def setUp(self):
        self.engine = create_engine("sqlite:///:memory:", connect_args={"check_same_thread": False})
        Base.metadata.create_all(bind=self.engine)
        self.Session = sessionmaker(bind=self.engine, autoflush=False, expire_on_commit=False)
        self.db = self.Session()

    def tearDown(self):
        self.db.close()
        self.engine.dispose()

    def _signup_or_login_email_otp(self, *, name: str, email: str, phone: str, role: str, mode: str):
        sent_otps = []

        async def fake_send(to_email: str, otp: str):
            sent_otps.append((to_email, otp))

        with patch("app.services.auth.send_otp_email", side_effect=fake_send):
            req_res = asyncio.run(
                request_email_otp(
                    db=self.db,
                    full_name=name,
                    email=email,
                    phone=phone,
                    role=role,
                    requester="10.0.0.1",
                    mode=mode,
                )
            )
        self.assertTrue(req_res["success"])
        self.assertEqual(len(sent_otps), 1)
        otp_code = sent_otps[0][1]
        ver_res = verify_email_otp(db=self.db, email=email, otp=otp_code)
        self.assertTrue(ver_res["success"])
        return ver_res

    def test_full_customer_and_rider_end_to_end_journey(self):
        # 1. RIDER SIGN UP (Phone = main key, Gmail = OTP receiver)
        rider_auth = self._signup_or_login_email_otp(
            name="Kamal Rider",
            email="kamal.first@gmail.com",
            phone="94771112222",
            role="driver",
            mode="signup",
        )
        self.assertEqual(rider_auth["phone"], "94771112222")
        self.assertEqual(rider_auth["email"], "kamal.first@gmail.com")
        rider = self.db.get(User, rider_auth["user_id"])

        # 2. CUSTOMER SIGN UP
        cust_auth = self._signup_or_login_email_otp(
            name="Nimal Customer",
            email="nimal.one@gmail.com",
            phone="94773334444",
            role="customer",
            mode="signup",
        )
        self.assertEqual(cust_auth["phone"], "94773334444")
        self.assertEqual(cust_auth["email"], "nimal.one@gmail.com")
        customer = self.db.get(User, cust_auth["user_id"])

        # 3. PHONE-FIRST RE-LOGIN WITH DIFFERENT GMAIL (must succeed, no "email is different" error!)
        cust_relogin = self._signup_or_login_email_otp(
            name="",
            email="nimal.second@gmail.com",
            phone="94773334444",
            role="customer",
            mode="login",
        )
        self.assertEqual(cust_relogin["user_id"], customer.id)
        self.assertEqual(cust_relogin["full_name"], "Nimal Customer")
        self.assertEqual(cust_relogin["email"], "nimal.second@gmail.com")

        # 4. RIDER BULK PASTE MENU IMPORT (tests Sri Lankan spelling, decimals, space portions, watalappan)
        raw_menu = """
        Chicken Kottu Normal 850 Full 1100
        2 paratta Rs. 120.50
        Prawn Deviled Half 220 / Full 420
        Watalappan Rs. 250
        Egg Rotti Rs. 150
        """
        parsed = import_driver_menu_text(
            data=DriverMenuTextImportInput(text=raw_menu), user=rider, db=self.db
        )
        self.assertTrue(parsed["success"])
        names_by_cat = {i["dish"]: i["category"] for i in parsed["items"]}
        self.assertEqual(names_by_cat["Watalappan"], "Drinks & Desserts")
        self.assertEqual(names_by_cat["Egg Rotti"], "Pittu, Rotti & Noodles")
        self.assertEqual(names_by_cat["2 paratta"], "Parotta & Curry")
        self.assertEqual(names_by_cat["Prawn Deviled"], "Curries")

        saved = bulk_save_driver_menu(
            data=DriverMenuBulkInput(
                pickup_address="Main Street Kitchen",
                items=[
                    DriverMenuBulkItemInput(name=i["name"], price=i["price"], photo=i["photo"])
                    for i in parsed["items"]
                ],
            ),
            user=rider,
            db=self.db,
        )
        self.assertGreaterEqual(saved["created"], 6)

        # 5. CUSTOMER FINDS RIDER & SEES ALL MENU ITEMS
        public_menu = get_menu(db=self.db)
        self.assertEqual(len(public_menu["drivers"]), 1)
        self.assertEqual(public_menu["drivers"][0]["id"], rider.id)
        self.assertEqual(len(public_menu["items"]), saved["created"])
        first_item = public_menu["items"][0]
        second_item = public_menu["items"][1]

        # 6. CUSTOMER PLACES ORDER (with delivery pin)
        order_res = create_food_order(
            data=OrderInput(
                driver_id=rider.id,
                items=[
                    OrderLineInput(id=first_item["id"], quantity=2, price=first_item["price"]),
                    OrderLineInput(id=second_item["id"], quantity=1, price=second_item["price"]),
                ],
                address="No 12, Ariviyal Nagar, Kilinochchi",
                note="Less spicy please",
                latitude=9.3803,
                longitude=80.4037,
                request_key="e2e-test-order-key-0001",
            ),
            user=customer,
            db=self.db,
        )
        self.assertTrue(order_res["success"])
        order_id = order_res["order"]["id"]
        self.assertEqual(order_res["order"]["delivery_fee"], 250)
        self.assertEqual(order_res["order"]["note"], "Less spicy please")

        # 7. CUSTOMER EDITS PENDING ORDER QUANTITIES
        edit_res = change_pending_order(
            order_id=order_id,
            data=PendingOrderChange(quantities={first_item["id"]: 3, second_item["id"]: 1}),
            user=customer,
            db=self.db,
        )
        self.assertTrue(edit_res["success"])
        self.assertEqual(edit_res["order"]["total"], first_item["price"] * 3 + second_item["price"])

        # 8. RIDER RECEIVES ORDER & ACCEPTS (start_delivery -> picked_up)
        rider_orders = get_driver_orders(user=rider, db=self.db)["orders"]
        self.assertEqual(len(rider_orders), 1)
        self.assertEqual(rider_orders[0]["id"], order_id)

        accept_res = update_driver_order_status(
            order_id=order_id,
            data=DriverStatusInput(status="start_delivery"),
            user=rider,
            db=self.db,
        )
        self.assertEqual(accept_res["status"], "picked_up")

        # 9. RIDER SHARES LIVE GPS & MOVES -> CUSTOMER TRACKS LIVE MOVEMENT
        loc1 = share_driver_location(
            data=DriverLocationInput(enabled=True, latitude=9.3810, longitude=80.4040),
            user=rider,
            db=self.db,
        )
        self.assertTrue(loc1["enabled"])
        self.assertEqual(loc1["active_orders"], 1)

        from fastapi import Response

        c_loc1 = get_order_location(order_id=order_id, response=Response(), user=customer, db=self.db)
        self.assertTrue(c_loc1["enabled"])
        self.assertAlmostEqual(c_loc1["latitude"], 9.3810, places=4)

        # Rider moves closer
        share_driver_location(
            data=DriverLocationInput(enabled=True, latitude=9.3805, longitude=80.4038),
            user=rider,
            db=self.db,
        )
        c_loc2 = get_order_location(order_id=order_id, response=Response(), user=customer, db=self.db)
        self.assertAlmostEqual(c_loc2["latitude"], 9.3805, places=4)

        # 10. RIDER MARKS DELIVERED -> LOCATION CLEARED -> CUSTOMER RATES -> EARNINGS UPDATED
        deliv_res = update_driver_order_status(
            order_id=order_id,
            data=DriverStatusInput(status="delivered"),
            user=rider,
            db=self.db,
        )
        self.assertEqual(deliv_res["status"], "delivered")

        rate_res = rate_food_order(
            order_id=order_id,
            data=OrderRatingInput(rating=5),
            user=customer,
            db=self.db,
        )
        self.assertTrue(rate_res["success"])

        earnings = get_driver_earnings(user=rider, db=self.db)
        self.assertEqual(earnings["today_trips"], 1)
        self.assertEqual(earnings["today_earnings"], 250)
        self.assertEqual(earnings["total_trips"], 1)
        self.assertEqual(earnings["average_rating"], 5.0)

        # 11. RIDER LOGOUT -> MENU & RIDER IMMEDIATELY HIDDEN FROM CUSTOMER APP
        revoke_session(self.db, rider_auth["refresh_token"])
        menu_after_logout = get_menu(db=self.db)
        self.assertEqual(len(menu_after_logout["drivers"]), 0)
        self.assertEqual(len(menu_after_logout["items"]), 0)

        # 12. RIDER LOGS BACK IN (WITH ANOTHER GMAIL) -> OLD MENU IMMEDIATELY RESTORED ON BOTH SIDES!
        rider_relogin = self._signup_or_login_email_otp(
            name="",
            email="kamal.other@gmail.com",
            phone="94771112222",
            role="driver",
            mode="login",
        )
        self.assertEqual(rider_relogin["user_id"], rider.id)
        menu_after_relogin = get_menu(db=self.db)
        self.assertEqual(len(menu_after_relogin["drivers"]), 1)
        self.assertEqual(len(menu_after_relogin["items"]), saved["created"])

        # 13. RIDER DELETE ALL MENU -> CLEARS ALL DISHES ON BOTH SIDES
        del_all = delete_all_driver_menu_items(user=rider, db=self.db)
        self.assertEqual(del_all["deleted"], saved["created"])
        self.assertEqual(len(get_driver_menu(user=rider, db=self.db)["items"]), 0)
        self.assertEqual(len(get_menu(db=self.db)["items"]), 0)


if __name__ == "__main__":
    unittest.main()
