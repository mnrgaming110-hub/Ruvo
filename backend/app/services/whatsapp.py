import re

import httpx

from app.config import settings
from app.services.sms import SMSDeliveryError


class WhatsAppDeliveryError(SMSDeliveryError):
    """Raised when Meta WhatsApp Cloud API rejects or fails OTP delivery."""


def _validate_recipient(phone: str) -> str:
    recipient = phone.strip().removeprefix("+")
    if not (
        recipient.startswith("947")
        and len(recipient) == 11
        and recipient.isascii()
        and recipient.isdecimal()
    ):
        raise WhatsAppDeliveryError("Invalid Sri Lankan mobile number.")
    return recipient


def _otp_message(otp: str) -> str:
    return (
        f"Your RUVO verification code is {otp}. "
        f"It expires in {settings.otp_expire_minutes} minutes. Do not share this code."
    )


def _build_whatsapp_payload(recipient: str, otp: str) -> dict:
    if settings.whatsapp_otp_mode == "text":
        return {
            "messaging_product": "whatsapp",
            "recipient_type": "individual",
            "to": recipient,
            "type": "text",
            "text": {
                "preview_url": False,
                "body": _otp_message(otp),
            },
        }

    template_name = settings.whatsapp_otp_template_name.strip()
    template_language = settings.whatsapp_otp_template_language.strip()
    if not template_name or not template_language:
        raise WhatsAppDeliveryError(
            "WhatsApp OTP template name and language must be configured."
        )

    components: list[dict] = [
        {
            "type": "body",
            "parameters": [{"type": "text", "text": otp}],
        }
    ]
    if settings.whatsapp_otp_include_copy_button:
        components.append(
            {
                "type": "button",
                "sub_type": "url",
                "index": "0",
                "parameters": [{"type": "text", "text": otp}],
            }
        )

    return {
        "messaging_product": "whatsapp",
        "recipient_type": "individual",
        "to": recipient,
        "type": "template",
        "template": {
            "name": template_name,
            "language": {"code": template_language},
            "components": components,
        },
    }


async def send_otp_whatsapp(phone: str, otp: str) -> dict:
    """Send a 6-digit RUVO login OTP through Meta WhatsApp Cloud API."""
    recipient = _validate_recipient(phone)
    phone_number_id = settings.whatsapp_phone_number_id.strip()
    access_token = settings.whatsapp_access_token.get_secret_value().strip()
    api_version = settings.whatsapp_api_version.strip()

    if not phone_number_id or not access_token:
        raise WhatsAppDeliveryError(
            "WhatsApp Cloud API credentials are not configured."
        )
    if not re.fullmatch(r"v\d+\.\d+", api_version) or not phone_number_id.isdigit():
        raise WhatsAppDeliveryError("Invalid WhatsApp Cloud API configuration.")

    url = f"https://graph.facebook.com/{api_version}/{phone_number_id}/messages"
    headers = {
        "Authorization": f"Bearer {access_token}",
        "Content-Type": "application/json",
        "Accept": "application/json",
    }
    payload = _build_whatsapp_payload(recipient, otp)

    try:
        async with httpx.AsyncClient(timeout=25.0) as client:
            response = await client.post(url, headers=headers, json=payload)

        try:
            result = response.json()
        except ValueError as exc:
            raise WhatsAppDeliveryError(
                "WhatsApp Cloud API returned an invalid response."
            ) from exc

        if response.status_code not in (200, 201):
            error_info = result.get("error") if isinstance(result, dict) else None
            detail = (
                error_info.get("message")
                if isinstance(error_info, dict)
                else None
            )
            raise WhatsAppDeliveryError(
                str(detail or "WhatsApp Cloud API rejected the OTP request.")
            )

        messages = result.get("messages") if isinstance(result, dict) else None
        message_id = (
            messages[0].get("id")
            if isinstance(messages, list) and messages and isinstance(messages[0], dict)
            else None
        )
        if not message_id:
            raise WhatsAppDeliveryError(
                "WhatsApp Cloud API did not confirm OTP message acceptance."
            )

        return {
            "success": True,
            "provider": "whatsapp_cloud",
            "channel": "whatsapp",
            "message_id": message_id,
            "delivery_status": "accepted",
        }

    except httpx.TimeoutException as exc:
        raise WhatsAppDeliveryError(
            "WhatsApp Cloud API timed out. OTP delivery is unconfirmed."
        ) from exc

    except httpx.RequestError as exc:
        raise WhatsAppDeliveryError(
            "Unable to connect to WhatsApp Cloud API."
        ) from exc
