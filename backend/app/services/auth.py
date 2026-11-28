from datetime import datetime, timedelta, timezone
from ipaddress import ip_address, ip_network

from fastapi import HTTPException
from sqlalchemy import delete, desc, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import settings
from app.models.user import User
from app.models.otp import OTPVerification

from app.core.security import (
    generate_otp,
    hash_otp,
    verify_otp_hash,
)

from app.services.sessions import begin_session
from app.services.sms import SMSDeliveryError, send_otp_sms
from app.services.usage_limits import UsageWindow, reserve_usage
from app.services.whatsapp import WhatsAppDeliveryError, send_otp_whatsapp


async def request_otp(
    db: Session,
    full_name: str,
    phone: str,
    role: str,
    requester: str,
):
    full_name = full_name.strip()
    phone = phone.strip()

    if len(full_name) < 3:
        raise HTTPException(400, "Enter your full name.")

    if role not in ("customer", "driver", "seller"):
        raise HTTPException(400, "Invalid account role.")

    if len(phone) != 11 or not phone.startswith("947") or not phone.isascii() or not phone.isdigit():
        raise HTTPException(
            400,
            "Invalid Sri Lankan mobile number."
        )

    try:
        address = ip_address(requester)
        if address.version == 6 and address.ipv4_mapped:
            address = address.ipv4_mapped
        if address.version == 6:
            subject = str(ip_network(f"{address}/64", strict=False))
        else:
            subject = str(address)
    except ValueError:
        subject = "unknown"

    reserve_usage(db, "otp_recipient", phone, 1, settings.otp_resend_seconds)
    reserve_usage(db, "otp_requester", subject, settings.otp_requests_per_ip_hour, 3600)
    reserve_usage(db, "otp_global", "", settings.otp_requests_global_hour, 3600)

    recipient_window = select(UsageWindow.expires_at).where(
        UsageWindow.scope == "otp_recipient", UsageWindow.subject == phone
    )
    reserved_until = db.scalar(recipient_window)
    # Charge delivery attempts even when the SMS gateway is unavailable.
    db.commit()
    otp = generate_otp()
    channel = settings.otp_channel
    try:
        if channel == "whatsapp":
            await send_otp_whatsapp(phone, otp)
        else:
            await send_otp_sms(phone, otp)
    except (SMSDeliveryError, WhatsAppDeliveryError):
        raise HTTPException(
            503,
            "WhatsApp verification code could not be sent. Try again after the resend cooldown."
            if channel == "whatsapp"
            else "SMS could not be sent. Try again after the resend cooldown.",
        )

    if db.scalar(recipient_window.with_for_update()) != reserved_until:
        raise HTTPException(409, "A newer code was requested. Use the latest code.")

    # Leave the current challenge intact until a replacement is accepted.
    db.execute(delete(OTPVerification).where(OTPVerification.phone == phone))
    db.add(
        OTPVerification(
            phone=phone,
            full_name=full_name,
            role=role,
            otp_hash=hash_otp(phone, otp),
            expires_at=datetime.now(timezone.utc)
            + timedelta(minutes=settings.otp_expire_minutes),
            attempts=0,
        )
    )
    db.commit()

    return {
        "success": True,
        "channel": channel,
        "message": (
            "WhatsApp verification code sent."
            if channel == "whatsapp"
            else "SMS request accepted by the provider."
        ),
        "expires_in_seconds": settings.otp_expire_minutes * 60,
        "resend_after_seconds": settings.otp_resend_seconds,
    }


def verify_registration_otp(
    db: Session,
    phone: str,
    otp: str,
):
    now = datetime.now(timezone.utc)

    record = db.scalar(
        select(OTPVerification)
        .where(OTPVerification.phone == phone)
        .order_by(desc(OTPVerification.created_at))
        .limit(1)
        .with_for_update()
    )

    if not record:
        raise HTTPException(
            400,
            "No active verification request. Request a new OTP."
        )

    expires = record.expires_at

    if expires.tzinfo is None:
        expires = expires.replace(tzinfo=timezone.utc)

    if now >= expires:
        db.delete(record)
        db.commit()

        raise HTTPException(
            400,
            "OTP expired. Request a new verification code."
        )

    if record.attempts >= settings.otp_max_attempts:
        db.delete(record)
        db.commit()

        raise HTTPException(
            429,
            "Maximum attempts reached. Request a new OTP."
        )

    record.attempts += 1

    if not verify_otp_hash(
        phone,
        otp,
        record.otp_hash,
    ):
        if record.attempts >= settings.otp_max_attempts:
            db.delete(record)

        db.commit()

        raise HTTPException(
            400,
            "Incorrect OTP."
        )

    existing_user = db.scalar(
        select(User).where(User.phone == phone)
    )

    if existing_user and (
        existing_user.role != record.role
        or not existing_user.is_active
        or not existing_user.is_phone_verified
    ):
        db.delete(record)
        db.commit()

        raise HTTPException(
            409,
            "This phone number is already registered."
        )

    user = existing_user
    if user is None:
        user = User(
            full_name=record.full_name,
            phone=record.phone,
            role=record.role,
            is_phone_verified=True,
            is_active=True,
        )
        db.add(user)
    db.delete(record)

    try:
        db.flush()
        credentials = begin_session(db, user)
        db.commit()

    except IntegrityError:
        db.rollback()

        raise HTTPException(
            409,
            "This phone number is already registered."
        )

    except Exception:
        db.rollback()

        raise HTTPException(
            500,
            "Account creation failed."
        )

    return {
        **credentials,
        "message": "Phone verified successfully.",
        "phone_verified": True,
    }
