from datetime import datetime, timedelta, timezone
from unittest import IsolatedAsyncioTestCase
from unittest.mock import AsyncMock, MagicMock, patch

from fastapi import HTTPException
from pydantic import SecretStr

from app.config import settings
from app.core.security import hash_otp
from app.models.email_auth import EmailOTPVerification
from app.services.auth import request_email_otp, verify_email_otp
from app.services.email_otp import EmailDeliveryError, send_otp_email


class EmailOTPTests(IsolatedAsyncioTestCase):
    async def test_send_otp_email_requires_smtp_config(self):
        with patch.multiple(settings, smtp_host="", smtp_from_email="", smtp_user=""):
            with self.assertRaises(EmailDeliveryError):
                await send_otp_email("test@example.com", "123456")

    async def test_send_otp_email_starttls(self):
        smtp_instance = MagicMock()
        smtp_cm = MagicMock()
        smtp_cm.__enter__.return_value = smtp_instance

        with (
            patch.multiple(
                settings,
                smtp_host="smtp.gmail.com",
                smtp_port=587,
                smtp_user="ruvo@gmail.com",
                smtp_password=SecretStr("app-password"),
                smtp_from_email="ruvo@gmail.com",
                smtp_use_ssl=False,
            ),
            patch("app.services.email_otp.smtplib.SMTP", return_value=smtp_cm),
        ):
            result = await send_otp_email("rider@example.com", "654321")

        self.assertEqual(result["channel"], "email")
        smtp_instance.starttls.assert_called_once()
        smtp_instance.login.assert_called_once_with("ruvo@gmail.com", "app-password")
        smtp_instance.send_message.assert_called_once()

    async def test_send_otp_email_brevo_https(self):
        captured: dict = {}

        class _Resp:
            status_code = 201
            text = '{"messageId":"<brevo-1>"}'

        async def fake_post(url: str, *, headers: dict, json: dict):
            captured["url"] = url
            captured["headers"] = headers
            captured["json"] = json
            return _Resp()

        cm = AsyncMock()
        cm.__aenter__.return_value.post = AsyncMock(side_effect=fake_post)

        with (
            patch.multiple(
                settings,
                brevo_api_key=SecretStr("xkeysib-test"),
                smtp_from_email="ruvo@gmail.com",
            ),
            patch("app.services.email_otp.httpx.AsyncClient", return_value=cm),
        ):
            result = await send_otp_email("customer@example.com", "987654")

        self.assertEqual(result["provider"], "brevo_https")
        self.assertEqual(captured["url"], "https://api.brevo.com/v3/smtp/email")
        self.assertEqual(captured["headers"]["api-key"], "xkeysib-test")
        self.assertEqual(captured["json"]["to"][0]["email"], "customer@example.com")
        self.assertIn("987654", captured["json"]["textContent"])

    async def test_request_and_verify_email_otp_for_customer_and_driver(self):
        for role in ("customer", "driver"):
            db = MagicMock()
            reserved_at = datetime.now(timezone.utc)
            db.scalar.side_effect = [reserved_at, reserved_at]
            with (
                patch("app.services.auth.reserve_usage"),
                patch("app.services.auth.generate_otp", return_value="112233"),
                patch(
                    "app.services.auth.send_otp_email",
                    new_callable=AsyncMock,
                    return_value={"success": True, "channel": "email"},
                ) as mail_mock,
            ):
                resp = await request_email_otp(
                    db=db,
                    full_name="Test Member",
                    email="user@example.com",
                    phone="94714253922",
                    role=role,
                    requester="192.0.2.10",
                )
            self.assertTrue(resp["success"])
            self.assertEqual(resp["channel"], "email")
            mail_mock.assert_awaited_once_with("user@example.com", "112233")

            verify_db = MagicMock()
            challenge = EmailOTPVerification(
                email="user@example.com",
                phone="94714253922",
                full_name="Test Member",
                role=role,
                otp_hash=hash_otp("user@example.com", "112233"),
                expires_at=datetime.now(timezone.utc) + timedelta(minutes=5),
                attempts=0,
            )
            verify_db.scalar.side_effect = [challenge, None, None]
            with patch(
                "app.services.auth.begin_session",
                return_value={
                    "success": True,
                    "access_token": "tok",
                    "refresh_token": "ref",
                    "role": role,
                    "full_name": "Test Member",
                    "user_id": 1,
                },
            ):
                verified = verify_email_otp(verify_db, "user@example.com", "112233")
            self.assertTrue(verified["success"])
            self.assertEqual(verified["role"], role)

    async def test_request_email_otp_returns_503_on_smtp_error(self):
        db = MagicMock()
        db.scalar.return_value = datetime.now(timezone.utc)
        with (
            patch("app.services.auth.reserve_usage"),
            patch("app.services.auth.generate_otp", return_value="112233"),
            patch(
                "app.services.auth.send_otp_email",
                new_callable=AsyncMock,
                side_effect=EmailDeliveryError("SMTP error"),
            ),
        ):
            with self.assertRaises(HTTPException) as ctx:
                await request_email_otp(
                    db=db,
                    full_name="Test Member",
                    email="user@example.com",
                    phone="94714253922",
                    role="customer",
                    requester="192.0.2.10",
                )
        self.assertEqual(ctx.exception.status_code, 503)
