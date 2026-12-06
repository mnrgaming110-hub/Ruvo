import httpx

from app.config import settings


class SMSDeliveryError(Exception):
    pass


async def send_otp_sms(phone: str, otp: str) -> dict:
    if settings.sms_provider.strip().lower() == "notifylk":
        return await _send_notifylk(phone, otp)
    return await _send_textbee(phone, otp)


def _otp_message(otp: str) -> str:
    return (
        f"Your RUVO verification code is {otp}. "
        f"It expires in {settings.otp_expire_minutes} minutes. Do not share this code."
    )


async def _send_notifylk(phone: str, otp: str) -> dict:
    recipient = phone.strip().removeprefix("+")
    if not (
        recipient.startswith("947") and len(recipient) == 11
        and recipient.isascii() and recipient.isdecimal()
    ):
        raise SMSDeliveryError("Invalid Sri Lankan mobile number.")
    fields = {
        "user_id": settings.notifylk_user_id.strip(),
        "api_key": settings.notifylk_api_key.strip(),
        "sender_id": settings.notifylk_sender_id.strip(),
    }
    if not all(fields.values()) or fields["sender_id"].lower() == "notifydemo":
        raise SMSDeliveryError("Notify.lk requires credentials and an approved OTP sender ID.")
    try:
        async with httpx.AsyncClient(timeout=25.0) as client:
            response = await client.post(
                "https://app.notify.lk/api/v1/send",
                data={**fields, "to": recipient, "message": _otp_message(otp)},
            )
        response.raise_for_status()
        result = response.json()
    except (httpx.HTTPError, ValueError) as error:
        raise SMSDeliveryError("Notify.lk did not confirm SMS acceptance.") from error
    if not isinstance(result, dict) or result.get("status") != "success":
        raise SMSDeliveryError("Notify.lk did not accept the SMS.")
    return {"success": True, "provider": "notifylk", "delivery_status": "accepted"}


async def _send_textbee(phone: str, otp: str) -> dict:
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

    message = _otp_message(otp)

    headers = {
        "x-api-key": api_key,
        "Content-Type": "application/json",
        "Accept": "application/json",
    }

    payload = {
        "deviceId": device_id,
        "recipients": [recipient],
        "simSlotIndex": 1,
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

        if response.status_code not in (200, 201, 202):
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
