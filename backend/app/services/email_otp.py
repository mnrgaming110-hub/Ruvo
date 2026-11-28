import asyncio
import smtplib
from email.message import EmailMessage

from app.config import settings


class EmailDeliveryError(Exception):
    """Raised when SMTP email OTP delivery fails or is unconfigured."""


def _send_smtp_sync(to_email: str, otp: str) -> None:
    host = settings.smtp_host.strip()
    user = settings.smtp_user.strip()
    password = settings.smtp_password.get_secret_value().strip()
    from_email = settings.smtp_from_email.strip() or user

    if not host or not from_email:
        raise EmailDeliveryError("Email OTP SMTP server is not configured.")

    message = EmailMessage()
    message["Subject"] = f"Your RUVO verification code: {otp}"
    message["From"] = f"RUVO <{from_email}>"
    message["To"] = to_email
    message.set_content(
        f"Your RUVO verification code is {otp}.\n\n"
        f"It expires in {settings.otp_expire_minutes} minutes. Do not share this code with anyone."
    )

    try:
        if settings.smtp_use_ssl:
            with smtplib.SMTP_SSL(host, settings.smtp_port, timeout=20) as smtp:
                if user and password:
                    smtp.login(user, password)
                smtp.send_message(message)
        else:
            with smtplib.SMTP(host, settings.smtp_port, timeout=20) as smtp:
                smtp.ehlo()
                smtp.starttls()
                smtp.ehlo()
                if user and password:
                    smtp.login(user, password)
                smtp.send_message(message)
    except (smtplib.SMTPException, OSError) as exc:
        raise EmailDeliveryError("Could not send verification email.") from exc


async def send_otp_email(to_email: str, otp: str) -> dict:
    """Send a 6-digit RUVO verification code to an email address via SMTP."""
    await asyncio.to_thread(_send_smtp_sync, to_email, otp)
    return {
        "success": True,
        "provider": "smtp",
        "channel": "email",
        "delivery_status": "accepted",
    }
