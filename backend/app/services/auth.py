from datetime import datetime, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy import select, desc
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import settings
from app.models.user import User
from app.models.otp import OTPVerification

from app.core.security import (
    generate_otp,
    hash_otp,
    verify_otp_hash,
    create_access_token,
)

from app.services.sms import (
    send_otp_sms,
    SMSDeliveryError,
)


async def request_otp(
    db: Session,
    full_name: str,
    phone: str,
    role: str,
):
    full_name = full_name.strip()
    phone = phone.strip()

    if len(full_name) < 3:
        raise HTTPException(400, "Enter your full name.")

    if role not in ("customer", "driver", "seller"):
        raise HTTPException(400, "Invalid account role.")

    if not phone.startswith("947") or len(phone) != 11:
        raise HTTPException(
            400,
            "Invalid Sri Lankan mobile number."
        )

    existing_user = db.scalar(
        select(User).where(User.phone == phone)
    )

    if existing_user and (
        existing_user.role != role
        or not existing_user.is_active
        or not existing_user.is_phone_verified
    ):
        raise HTTPException(
            409,
            "This phone number is already registered."
        )

    now = datetime.now(timezone.utc)

    latest = db.scalar(
        select(OTPVerification)
        .where(OTPVerification.phone == phone)
        .order_by(desc(OTPVerification.created_at))
        .limit(1)
    )

    if latest:
        created = latest.created_at

        if created.tzinfo is None:
            created = created.replace(tzinfo=timezone.utc)

        elapsed = (now - created).total_seconds()

        if elapsed < settings.otp_resend_seconds:
            remaining = max(
                1,
                int(settings.otp_resend_seconds - elapsed) + 1
            )

            raise HTTPException(
                429,
                f"Please wait {remaining} seconds before requesting another OTP."
            )

    otp = generate_otp()

    record = OTPVerification(
        phone=phone,
        full_name=full_name,
        role=role,
        otp_hash=hash_otp(phone, otp),
        expires_at=now + timedelta(
            minutes=settings.otp_expire_minutes
        ),
        attempts=0,
    )

    db.add(record)

    try:
        db.commit()
        db.refresh(record)

    except Exception:
        db.rollback()
        raise HTTPException(
            500,
            "Unable to save verification request."
        )

    try:
        sms_result = await send_otp_sms(phone, otp)

    except SMSDeliveryError:
        db.delete(record)
        db.commit()

        raise HTTPException(
            503,
            "SMS could not be submitted. Check SMS provider configuration."
        )

    except Exception:
        db.delete(record)
        db.commit()

        raise HTTPException(
            503,
            "SMS service is temporarily unavailable."
        )

    return {
        "success": True,
        "message": "SMS request accepted by the provider.",
        "delivery_status": sms_result.get("delivery_status"),
        "message_uid": sms_result.get("message_uid"),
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
        db.commit()
        db.refresh(user)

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

    token = create_access_token(
        user_id=user.id,
        role=user.role,
    )

    return {
        "success": True,
        "message": "Phone verified successfully.",
        "access_token": token,
        "token_type": "bearer",
        "user_id": user.id,
        "full_name": user.full_name,
        "role": user.role,
        "phone_verified": True,
    }
