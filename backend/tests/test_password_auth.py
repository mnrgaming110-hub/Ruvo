from unittest import TestCase
from unittest.mock import MagicMock, patch

from fastapi import HTTPException

from app.core.security import hash_password, verify_password
from app.models.user import User
from app.models.user_password import UserPassword
from app.services.auth import login_with_password, register_with_password


class PasswordAuthTests(TestCase):
    def test_scrypt_password_hash_and_verify(self):
        encoded = hash_password("ruvoPass123")
        self.assertTrue(encoded.startswith("scrypt$"))
        self.assertTrue(verify_password("ruvoPass123", encoded))
        self.assertFalse(verify_password("wrongPass", encoded))
        self.assertFalse(verify_password("ruvoPass123", "invalid-format"))

    def test_register_new_customer_and_driver(self):
        for role in ("customer", "driver"):
            db = MagicMock()
            db.scalar.return_value = None
            with (
                patch("app.services.auth.reserve_usage"),
                patch(
                    "app.services.auth.begin_session",
                    return_value={
                        "success": True,
                        "access_token": "tok",
                        "refresh_token": "ref",
                        "role": role,
                        "full_name": "Aslam Omar",
                        "user_id": 1,
                    },
                ),
            ):
                result = register_with_password(
                    db=db,
                    full_name="Aslam Omar",
                    phone="94771234567",
                    password="secret123",
                    role=role,
                    requester="192.0.2.10",
                )
            self.assertTrue(result["success"])
            self.assertEqual(result["role"], role)
            self.assertTrue(result["phone_verified"])

    def test_register_rejects_cross_role_and_existing_password(self):
        existing_driver = User(
            id=5,
            full_name="Existing Rider",
            phone="94771234567",
            role="driver",
            is_phone_verified=True,
            is_active=True,
        )
        db = MagicMock()
        db.scalar.return_value = existing_driver
        with patch("app.services.auth.reserve_usage"):
            with self.assertRaises(HTTPException) as ctx:
                register_with_password(
                    db=db,
                    full_name="Customer Name",
                    phone="94771234567",
                    password="secret123",
                    role="customer",
                    requester="192.0.2.10",
                )
        self.assertEqual(ctx.exception.status_code, 409)

        db2 = MagicMock()
        db2.scalar.return_value = existing_driver
        db2.get.return_value = UserPassword(
            user_id=5, password_hash=hash_password("alreadySet")
        )
        with patch("app.services.auth.reserve_usage"):
            with self.assertRaises(HTTPException) as ctx2:
                register_with_password(
                    db=db2,
                    full_name="Existing Rider",
                    phone="94771234567",
                    password="newPassword",
                    role="driver",
                    requester="192.0.2.10",
                )
        self.assertEqual(ctx2.exception.status_code, 409)

    def test_login_verifies_password_and_role(self):
        user = User(
            id=9,
            full_name="Test Customer",
            phone="94771234567",
            role="customer",
            is_phone_verified=True,
            is_active=True,
        )
        pw = UserPassword(user_id=9, password_hash=hash_password("mypassword"))

        db = MagicMock()
        db.scalar.return_value = user
        db.get.return_value = pw
        with (
            patch("app.services.auth.reserve_usage"),
            patch(
                "app.services.auth.begin_session",
                return_value={
                    "success": True,
                    "access_token": "tok",
                    "refresh_token": "ref",
                    "role": "customer",
                    "full_name": "Test Customer",
                    "user_id": 9,
                },
            ),
        ):
            res = login_with_password(
                db=db,
                phone="94771234567",
                password="mypassword",
                role="customer",
                requester="192.0.2.10",
            )
        self.assertTrue(res["success"])
        self.assertEqual(res["role"], "customer")

        # Wrong password -> 401
        with patch("app.services.auth.reserve_usage"):
            with self.assertRaises(HTTPException) as ctx:
                login_with_password(
                    db=db,
                    phone="94771234567",
                    password="wrongpassword",
                    role="customer",
                    requester="192.0.2.10",
                )
        self.assertEqual(ctx.exception.status_code, 401)

        # Wrong role -> 401
        with patch("app.services.auth.reserve_usage"):
            with self.assertRaises(HTTPException) as ctx2:
                login_with_password(
                    db=db,
                    phone="94771234567",
                    password="mypassword",
                    role="driver",
                    requester="192.0.2.10",
                )
        self.assertEqual(ctx2.exception.status_code, 401)
