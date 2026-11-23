import httpx

from app.config import settings


class SMSDeliveryError(Exception):
    pass


async def send_otp_sms(phone: str, otp: str) -> dict:
    api_key = settings.textbee_api_key.strip()
    device_id = settings.textbee_device_id.strip()
    base_url = settings.textbee_api_url.rstrip("/")

    if not api_key:
        raise SMSDeliveryError("Textbee API key is missing.")

    if not device_id:
        raise SMSDeliveryError("Textbee device ID is missing.")

    phone = phone.strip()

    if phone.startswith("947") and len(phone) == 11:
        recipient = "+" + phone
    elif phone.startswith("+947") and len(phone) == 12:
        recipient = phone
    else:
        raise SMSDeliveryError("Invalid Sri Lankan mobile number.")

    message = (
        f"Your RUVO verification code is {otp}. "
        f"It expires in {settings.otp_expire_minutes} minutes. Do not share this code."
    )

    headers = {
        "x-api-key": api_key,
        "Content-Type": "application/json",
        "Accept": "application/json",
    }

    payload = {
        "deviceId": device_id,
        "recipients": [recipient],
        "message": message,
    }

    try:
        async with httpx.AsyncClient(timeout=25.0) as client:
            response = await client.post(
                f"{base_url}/gateway/send-sms",
                headers=headers,
                json=payload,
            )

        try:
            result = response.json()
        except ValueError:
            raise SMSDeliveryError(
                "Textbee returned an invalid response."
            )

        if response.status_code != 200:
            detail = (
                result.get("message")
                or result.get("error")
                or "Textbee rejected the SMS request."
            )
            raise SMSDeliveryError(str(detail))

        data = result.get("data") or {}

        warning = data.get("warning")
        if isinstance(warning, dict) and warning.get("code") == "SMS_PERMISSION_MISSING":
            raise SMSDeliveryError("The Textbee sender is missing SMS permission.")
        if data.get("success") is False:
            raise SMSDeliveryError(
                data.get("message", "Textbee did not accept the SMS.")
            )

        if data.get("failureCount", 0) > 0:
            raise SMSDeliveryError(
                "Textbee could not dispatch the SMS."
            )

        accepted = (
            data.get("success") is True
            or bool(data.get("smsBatchId"))
            or data.get("successCount", 0) > 0
        )

        if not accepted:
            raise SMSDeliveryError(
                "Textbee did not confirm that the SMS was accepted."
            )

        return {
            "success": True,
            "provider": "textbee",
            "sms_batch_id": data.get("smsBatchId"),
            "delivery_status": "accepted",
            "recipient_count": data.get("recipientCount", 1),
            "warning": data.get("warning"),
        }

    except httpx.TimeoutException:
        raise SMSDeliveryError(
            "Textbee timed out. SMS delivery is unconfirmed."
        )

    except httpx.RequestError:
        raise SMSDeliveryError(
            "Unable to connect to Textbee."
        )
