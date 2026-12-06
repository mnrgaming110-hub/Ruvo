import asyncio
import logging
import smtplib
from email.message import EmailMessage

import httpx

from app.config import settings

logger = logging.getLogger("uvicorn.error")


class EmailDeliveryError(Exception):
    """Raised when email OTP delivery fails or is unconfigured."""


def _otp_subject(otp: str) -> str:
    return f"Your RUVO verification code: {otp}"


def _otp_body(otp: str) -> str:
    return (
        f"Your RUVO verification code is {otp}.\n\n"
        f"It expires in {settings.otp_expire_minutes} minutes. Do not share this code with anyone."
    )


async def _send_via_brevo_https(to_email: str, otp: str) -> dict:
    api_key = settings.brevo_api_key.get_secret_value().strip()
    from_email = settings.smtp_from_email.strip() or settings.smtp_user.strip()
    if not api_key or not from_email:
        logger.error("Brevo HTTPS email failed: BREVO_API_KEY or SMTP_FROM_EMAIL is empty.")
        raise EmailDeliveryError("Email API is not configured.")

    payload = {
        "sender": {"name": "RUVO", "email": from_email},
        "to": [{"email": to_email}],
        "subject": _otp_subject(otp),
        "textContent": _otp_body(otp),
    }
    headers = {
        "api-key": api_key,
        "Content-Type": "application/json",
        "Accept": "application/json",
    }
    try:
        async with httpx.AsyncClient(timeout=20.0) as client:
            response = await client.post(
                "https://api.brevo.com/v3/smtp/email",
                headers=headers,
                json=payload,
            )
        if response.status_code not in (200, 201, 202):
            logger.error(
                "Brevo HTTPS email rejected (%s): %s",
                response.status_code,
                response.text[:300],
            )
            raise EmailDeliveryError("Email provider rejected the verification code.")
        return {
            "success": True,
            "provider": "brevo_https",
            "channel": "email",
            "delivery_status": "accepted",
        }
    except (httpx.HTTPError, OSError) as exc:
        logger.error("Brevo HTTPS email error (%s): %s", type(exc).__name__, exc)
        raise EmailDeliveryError("Could not connect to email provider.") from exc


def _send_via_smtp(
    host: str,
    port: int,
    user: str,
    password: str,
    message: EmailMessage,
    *,
    use_ssl: bool,
) -> None:
    if use_ssl:
        with smtplib.SMTP_SSL(host, port, timeout=15) as smtp:
            if user and password:
                smtp.login(user, password)
            smtp.send_message(message)
    else:
        with smtplib.SMTP(host, port, timeout=15) as smtp:
            smtp.ehlo()
            smtp.starttls()
            smtp.ehlo()
            if user and password:
                smtp.login(user, password)
            smtp.send_message(message)


def _send_smtp_sync(to_email: str, otp: str) -> None:
    host = settings.smtp_host.strip()
    user = settings.smtp_user.strip()
    password = "".join(settings.smtp_password.get_secret_value().split())
    from_email = settings.smtp_from_email.strip() or user

    if not host or not from_email:
        logger.error("Email OTP failed: SMTP_HOST or SMTP_FROM_EMAIL is empty.")
        raise EmailDeliveryError("Email OTP SMTP server is not configured.")

    message = EmailMessage()
    message["Subject"] = _otp_subject(otp)
    message["From"] = f"RUVO <{from_email}>"
    message["To"] = to_email
    message.set_content(_otp_body(otp))

    try:
        _send_via_smtp(
            host,
            settings.smtp_port,
            user,
            password,
            message,
            use_ssl=settings.smtp_use_ssl,
        )
    except OSError as exc:
        if not settings.smtp_use_ssl and settings.smtp_port == 587:
            logger.warning(
                "SMTP port 587 failed (%s: %s); retrying SSL port 465.",
                type(exc).__name__,
                exc,
            )
            try:
                _send_via_smtp(host, 465, user, password, message, use_ssl=True)
                return
            except (smtplib.SMTPException, OSError) as ssl_exc:
                logger.error(
                    "SMTP SSL port 465 failed (%s): %s",
                    type(ssl_exc).__name__,
                    ssl_exc,
                )
                raise EmailDeliveryError("Could not send verification email.") from ssl_exc
        logger.error("SMTP network error (%s): %s", type(exc).__name__, exc)
        raise EmailDeliveryError("Could not send verification email.") from exc
    except smtplib.SMTPException as exc:
        logger.error("SMTP protocol error (%s): %s", type(exc).__name__, exc)
        raise EmailDeliveryError("Could not send verification email.") from exc


async def send_otp_email(to_email: str, otp: str) -> dict:
    """Send a 6-digit RUVO verification code via Brevo HTTPS API (preferred) or SMTP."""
    if settings.brevo_api_key.get_secret_value().strip():
        return await _send_via_brevo_https(to_email, otp)
    await asyncio.to_thread(_send_smtp_sync, to_email, otp)
    return {
        "success": True,
        "provider": "smtp",
        "channel": "email",
        "delivery_status": "accepted",
    }
