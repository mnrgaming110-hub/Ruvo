import asyncio
from datetime import datetime, timezone
from unittest import IsolatedAsyncioTestCase
from unittest.mock import AsyncMock, MagicMock, patch

import httpx
from fastapi import HTTPException
from pydantic import SecretStr

from app.config import settings
from app.services.auth import request_otp
from app.services.whatsapp import WhatsAppDeliveryError, send_otp_whatsapp


class _FakeResponse:
    def __init__(self, status_code: int, body: dict):
        self.status_code = status_code
        self._body = body

    def json(self) -> dict:
        return self._body


class WhatsAppOTPTests(IsolatedAsyncioTestCase):
    async def test_send_otp_whatsapp_template_payload(self):
        captured: dict = {}

        async def fake_post(url: str, *, headers: dict, json: dict):
            captured["url"] = url
            captured["headers"] = headers
            captured["json"] = json
            return _FakeResponse(200, {"messages": [{"id": "wamid.test123"}]})

        client_cm = AsyncMock()
        client_cm.__aenter__.return_value.post = AsyncMock(side_effect=fake_post)

        with (
            patch.multiple(
                settings,
                whatsapp_api_version="v21.0",
                whatsapp_phone_number_id="123456789012345",
                whatsapp_access_token=SecretStr("meta-token-xyz"),
                whatsapp_otp_template_name="ruvo_auth_otp",
                whatsapp_otp_template_language="en_US",
                whatsapp_otp_include_copy_button=True,
                whatsapp_otp_mode="template",
            ),
            patch("app.services.whatsapp.httpx.AsyncClient", return_value=client_cm),
        ):
            result = await send_otp_whatsapp("94771234567", "654321")

        self.assertEqual(result["provider"], "whatsapp_cloud")
        self.assertEqual(result["channel"], "whatsapp")
        self.assertEqual(result["message_id"], "wamid.test123")
        self.assertEqual(
            captured["url"],
            "https://graph.facebook.com/v21.0/123456789012345/messages",
        )
        self.assertEqual(captured["headers"]["Authorization"], "Bearer meta-token-xyz")
        self.assertEqual(captured["json"]["to"], "94771234567")
        self.assertEqual(captured["json"]["type"], "template")
        self.assertEqual(captured["json"]["template"]["name"], "ruvo_auth_otp")
        self.assertEqual(len(captured["json"]["template"]["components"]), 2)
        self.assertEqual(
            captured["json"]["template"]["components"][0]["parameters"][0]["text"],
            "654321",
        )
        self.assertEqual(
            captured["json"]["template"]["components"][1]["parameters"][0]["text"],
            "654321",
        )

    async def test_send_otp_whatsapp_text_mode_and_body_only_template(self):
        captured: list[dict] = []

        async def fake_post(url: str, *, headers: dict, json: dict):
            captured.append(json)
            return _FakeResponse(200, {"messages": [{"id": "wamid.ok"}]})

        client_cm = AsyncMock()
        client_cm.__aenter__.return_value.post = AsyncMock(side_effect=fake_post)

        with (
            patch.multiple(
                settings,
                whatsapp_api_version="v21.0",
                whatsapp_phone_number_id="123456789012345",
                whatsapp_access_token=SecretStr("meta-token-xyz"),
                whatsapp_otp_template_name="ruvo_auth_otp",
                whatsapp_otp_template_language="en_US",
                whatsapp_otp_include_copy_button=False,
                whatsapp_otp_mode="template",
            ),
            patch("app.services.whatsapp.httpx.AsyncClient", return_value=client_cm),
        ):
            await send_otp_whatsapp("+94771234567", "112233")

        self.assertEqual(len(captured[0]["template"]["components"]), 1)

        with (
            patch.multiple(
                settings,
                whatsapp_api_version="v21.0",
                whatsapp_phone_number_id="123456789012345",
                whatsapp_access_token=SecretStr("meta-token-xyz"),
                whatsapp_otp_mode="text",
            ),
            patch("app.services.whatsapp.httpx.AsyncClient", return_value=client_cm),
        ):
            await send_otp_whatsapp("94771234567", "998877")

        self.assertEqual(captured[1]["type"], "text")
        self.assertIn("998877", captured[1]["text"]["body"])

    async def test_send_otp_whatsapp_error_paths(self):
        with patch.multiple(
            settings,
            whatsapp_phone_number_id="",
            whatsapp_access_token=SecretStr(""),
        ):
            with self.assertRaises(WhatsAppDeliveryError):
                await send_otp_whatsapp("94771234567", "123456")

        client_cm = AsyncMock()
        client_cm.__aenter__.return_value.post = AsyncMock(
            return_value=_FakeResponse(
                400,
                {"error": {"message": "(#132000) Number of parameters does not match"}},
            )
        )
        with (
            patch.multiple(
                settings,
                whatsapp_api_version="v21.0",
                whatsapp_phone_number_id="123456789012345",
                whatsapp_access_token=SecretStr("meta-token-xyz"),
                whatsapp_otp_mode="template",
            ),
            patch("app.services.whatsapp.httpx.AsyncClient", return_value=client_cm),
        ):
            with self.assertRaises(WhatsAppDeliveryError) as ctx:
                await send_otp_whatsapp("94771234567", "123456")
            self.assertIn("#132000", str(ctx.exception))

        timeout_cm = AsyncMock()
        timeout_cm.__aenter__.return_value.post = AsyncMock(
            side_effect=httpx.TimeoutException("timeout")
        )
        with (
            patch.multiple(
                settings,
                whatsapp_api_version="v21.0",
                whatsapp_phone_number_id="123456789012345",
                whatsapp_access_token=SecretStr("meta-token-xyz"),
            ),
            patch("app.services.whatsapp.httpx.AsyncClient", return_value=timeout_cm),
        ):
            with self.assertRaises(WhatsAppDeliveryError):
                await send_otp_whatsapp("94771234567", "123456")

    async def test_request_otp_routes_customer_and_driver_via_whatsapp(self):
        for role in ("customer", "driver"):
            db = MagicMock()
            reserved_at = datetime.now(timezone.utc)
            db.scalar.side_effect = [reserved_at, reserved_at]
            with (
                patch.object(settings, "otp_channel", "whatsapp"),
                patch("app.services.auth.reserve_usage"),
                patch("app.services.auth.generate_otp", return_value="246810"),
                patch(
                    "app.services.auth.send_otp_whatsapp",
                    new_callable=AsyncMock,
                    return_value={"success": True, "channel": "whatsapp"},
                ) as wa_mock,
            ):
                response = await request_otp(
                    db=db,
                    full_name="Test User",
                    phone="94771234567",
                    role=role,
                    requester="192.0.2.10",
                )
            self.assertTrue(response["success"])
            self.assertEqual(response["channel"], "whatsapp")
            wa_mock.assert_awaited_once_with("94771234567", "246810")

    async def test_request_otp_returns_503_when_whatsapp_fails(self):
        db = MagicMock()
        db.scalar.return_value = datetime.now(timezone.utc)
        with (
            patch.object(settings, "otp_channel", "whatsapp"),
            patch("app.services.auth.reserve_usage"),
            patch("app.services.auth.generate_otp", return_value="246810"),
            patch(
                "app.services.auth.send_otp_whatsapp",
                new_callable=AsyncMock,
                side_effect=WhatsAppDeliveryError("Template missing"),
            ),
        ):
            with self.assertRaises(HTTPException) as ctx:
                await request_otp(
                    db=db,
                    full_name="Test User",
                    phone="94771234567",
                    role="customer",
                    requester="192.0.2.10",
                )
        self.assertEqual(ctx.exception.status_code, 503)
        self.assertIn("Verification code", ctx.exception.detail)

    async def test_auto_channel_uses_sms_when_whatsapp_unconfigured(self):
        db = MagicMock()
        reserved_at = datetime.now(timezone.utc)
        db.scalar.side_effect = [reserved_at, reserved_at]
        with (
            patch.multiple(
                settings,
                otp_channel="auto",
                whatsapp_phone_number_id="",
                whatsapp_access_token=SecretStr(""),
                textbee_api_key="tb-key",
                textbee_device_id="tb-dev",
            ),
            patch("app.services.auth.reserve_usage"),
            patch("app.services.auth.generate_otp", return_value="135790"),
            patch(
                "app.services.auth.send_otp_sms",
                new_callable=AsyncMock,
                return_value={"success": True},
            ) as sms_mock,
        ):
            response = await request_otp(
                db=db,
                full_name="Test User",
                phone="94771234567",
                role="customer",
                requester="192.0.2.10",
            )
        self.assertTrue(response["success"])
        self.assertEqual(response["channel"], "sms")
        sms_mock.assert_awaited_once_with("94771234567", "135790")
