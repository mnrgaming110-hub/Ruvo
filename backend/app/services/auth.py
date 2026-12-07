from datetime import datetime, timedelta, timezone
from ipaddress import ip_address, ip_network

from fastapi import HTTPException
from sqlalchemy import delete, desc, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.config import settings
from app.models.user import User
from app.models.otp import OTPVerification
from app.models.email_auth import EmailOTPVerification, UserEmail
from app.models.user_password import UserPassword

from app.core.security import (
    generate_otp,
    hash_otp,
    hash_password,
    verify_otp_hash,
    verify_password,
)

from app.services.email_otp import EmailDeliveryError, send_otp_email
from app.services.sessions import begin_session
from app.services.sms import SMSDeliveryError, send_otp_sms
from app.services.usage_limits import (
    UsageLimitError,
    UsageWindow,
    release_usage,
    reserve_usage,
)
from app.services.whatsapp import WhatsAppDeliveryError, send_otp_whatsapp


def _has_whatsapp_config() -> bool:
    return bool(
        settings.whatsapp_phone_number_id.strip()
        and settings.whatsapp_access_token.get_secret_value().strip()
    )


def _has_sms_config() -> bool:
    if settings.sms_provider.strip().lower() == "notifylk":
        return bool(
            settings.notifylk_user_id.strip()
            and settings.notifylk_api_key.strip()
            and settings.notifylk_sender_id.strip()
        )
    return bool(settings.textbee_api_key.strip() and settings.textbee_device_id.strip())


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
    delivered_channel = "sms"
    try:
        if channel == "whatsapp":
            await send_otp_whatsapp(phone, otp)
            delivered_channel = "whatsapp"
        elif channel == "sms":
            await send_otp_sms(phone, otp)
            delivered_channel = "sms"
        else:
            if _has_whatsapp_config():
                try:
                    await send_otp_whatsapp(phone, otp)
                    delivered_channel = "whatsapp"
                except WhatsAppDeliveryError:
                    if not _has_sms_config():
                        raise
                    await send_otp_sms(phone, otp)
                    delivered_channel = "sms"
            else:
                await send_otp_sms(phone, otp)
                delivered_channel = "sms"
    except (SMSDeliveryError, WhatsAppDeliveryError):
        raise HTTPException(
            503,
            "Verification code could not be sent. Try again after the resend cooldown.",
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
        "channel": delivered_channel,
        "message": (
            "WhatsApp verification code sent."
            if delivered_channel == "whatsapp"
            else "SMS verification code sent."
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

        raise UsageLimitError(
            retry_after_seconds=settings.otp_resend_seconds,
            detail="Maximum attempts reached. Request a new OTP.",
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


def _requester_subject(requester: str) -> str:
    try:
        address = ip_address(requester)
        if address.version == 6 and address.ipv4_mapped:
            address = address.ipv4_mapped
        if address.version == 6:
            return str(ip_network(f"{address}/64", strict=False))
        return str(address)
    except ValueError:
        return "unknown"


def register_with_password(
    db: Session,
    full_name: str,
    phone: str,
    password: str,
    role: str,
    requester: str,
) -> dict:
    full_name = full_name.strip()
    phone = phone.strip()

    if len(full_name) < 3:
        raise HTTPException(400, "Enter your full name.")
    if role not in ("customer", "driver", "seller"):
        raise HTTPException(400, "Invalid account role.")
    if len(phone) != 11 or not phone.startswith("947") or not phone.isascii() or not phone.isdigit():
        raise HTTPException(400, "Invalid Sri Lankan mobile number.")
    if len(password) < 6 or len(password) > 128:
        raise HTTPException(400, "Password must be at least 6 characters.")

    subject = _requester_subject(requester)
    reserve_usage(db, "pw_register_ip", subject, 20, 3600)
    reserve_usage(db, "pw_register_phone", phone, 5, 3600)

    existing_user = db.scalar(
        select(User).where(User.phone == phone).with_for_update()
    )

    if existing_user is not None:
        db.commit()
        raise HTTPException(
            409,
            "This phone number is already registered. Sign in with your password or OTP.",
        )

    user = User(
        full_name=full_name,
        phone=phone,
        role=role,
        is_phone_verified=True,
        is_active=True,
    )
    db.add(user)
    db.flush()
    db.add(UserPassword(user_id=user.id, password_hash=hash_password(password)))

    try:
        db.flush()
        credentials = begin_session(db, user)
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(409, "This phone number is already registered.")
    except Exception:
        db.rollback()
        raise HTTPException(500, "Account creation failed.")

    if user.role == "driver":
        try:
            from app.api.food import ensure_driver_catalog

            ensure_driver_catalog(db, user)
        except Exception:
            db.rollback()

    return {
        **credentials,
        "message": "Account ready.",
        "phone_verified": True,
    }


def login_with_password(
    db: Session,
    phone: str,
    password: str,
    role: str,
    requester: str,
) -> dict:
    phone = phone.strip()
    if role not in ("customer", "driver", "seller"):
        raise HTTPException(400, "Invalid account role.")
    if len(phone) != 11 or not phone.startswith("947") or not phone.isascii() or not phone.isdigit():
        raise HTTPException(400, "Invalid Sri Lankan mobile number.")

    subject = _requester_subject(requester)
    reserve_usage(db, "pw_login_ip", subject, 30, 3600)
    reserve_usage(db, "pw_login_phone", phone, 10, 900)

    user = db.scalar(select(User).where(User.phone == phone))
    pw_record = db.get(UserPassword, user.id) if user is not None else None

    if (
        user is None
        or not user.is_active
        or user.role != role
        or pw_record is None
        or not verify_password(password, pw_record.password_hash)
    ):
        db.commit()
        raise HTTPException(401, "Incorrect phone number or password.")

    if not user.is_phone_verified:
        user.is_phone_verified = True

    credentials = begin_session(db, user)
    db.commit()
    return {
        **credentials,
        "message": "Signed in successfully.",
        "phone_verified": True,
    }


async def request_email_otp(
    db: Session,
    full_name: str,
    email: str,
    phone: str,
    role: str,
    requester: str,
    mode: str = "auto",
) -> dict:
    full_name = full_name.strip()
    email = email.strip().lower()
    phone = phone.strip()

    if role not in ("customer", "driver", "seller"):
        raise HTTPException(400, "Invalid account role.")
    if len(phone) != 11 or not phone.startswith("947") or not phone.isascii() or not phone.isdigit():
        raise HTTPException(400, "Invalid Sri Lankan mobile number.")
    local, sep, domain = email.partition("@")
    if not sep or not local or "." not in domain or " " in email:
        raise HTTPException(400, "Enter a valid email address.")

    # Phone number is the main account key (1 phone = 1 account).
    # Validate login vs signup mode BEFORE burning OTP cooldown.
    existing_user = (
        db.scalar(select(User).where(User.phone == phone))
        if mode != "auto"
        else None
    )
    if not isinstance(existing_user, User):
        existing_user = None
    if mode == "login" and existing_user is None:
        raise HTTPException(
            404,
            "No account found for this phone number. Switch to Sign Up to create one.",
        )
    if mode == "signup" and existing_user is not None:
        raise HTTPException(
            409,
            "This phone number already has an account. Switch to Sign In to log in.",
        )
    if existing_user is not None and (existing_user.role != role or not existing_user.is_active):
        raise HTTPException(
            409,
            f"This phone number is already registered as a {existing_user.role}.",
        )
    effective_name = existing_user.full_name if existing_user is not None else full_name
    if len(effective_name) < 3:
        raise HTTPException(400, "Enter your full name.")

    subject = _requester_subject(requester)
    email_key = email[:64]
    account_limit = settings.otp_requests_per_account_10m
    reserve_usage(db, "email_otp_phone", phone, account_limit, 600)
    reserve_usage(db, "email_otp_addr", email_key, account_limit, 600)
    reserve_usage(db, "otp_requester", subject, settings.otp_requests_per_ip_hour, 3600)
    reserve_usage(db, "otp_global", "", settings.otp_requests_global_hour, 3600)
    db.commit()

    otp = generate_otp()
    try:
        await send_otp_email(email, otp)
    except EmailDeliveryError:
        release_usage(db, "email_otp_phone", phone)
        release_usage(db, "email_otp_addr", email_key)
        db.commit()
        raise HTTPException(
            503,
            "Verification email could not be sent. Try again after the resend cooldown.",
        )

    db.execute(delete(EmailOTPVerification).where(EmailOTPVerification.email == email))
    db.add(
        EmailOTPVerification(
            email=email,
            phone=phone,
            full_name=effective_name,
            role=role,
            otp_hash=hash_otp(email, otp),
            expires_at=datetime.now(timezone.utc)
            + timedelta(minutes=settings.otp_expire_minutes),
            attempts=0,
        )
    )
    db.commit()

    return {
        "success": True,
        "channel": "email",
        "message": "Verification code sent to your email.",
        "expires_in_seconds": settings.otp_expire_minutes * 60,
        "resend_after_seconds": settings.otp_resend_seconds,
    }


def verify_email_otp(
    db: Session,
    email: str,
    otp: str,
) -> dict:
    now = datetime.now(timezone.utc)
    email = email.strip().lower()

    record = db.scalar(
        select(EmailOTPVerification)
        .where(EmailOTPVerification.email == email)
        .order_by(desc(EmailOTPVerification.created_at))
        .limit(1)
        .with_for_update()
    )
    if not record:
        raise HTTPException(400, "No active verification request. Request a new OTP.")

    expires = record.expires_at
    if expires.tzinfo is None:
        expires = expires.replace(tzinfo=timezone.utc)
    if now >= expires:
        db.delete(record)
        db.commit()
        raise HTTPException(400, "OTP expired. Request a new verification code.")

    if record.attempts >= settings.otp_max_attempts:
        db.delete(record)
        db.commit()
        raise UsageLimitError(
            retry_after_seconds=settings.otp_resend_seconds,
            detail="Maximum attempts reached. Request a new OTP.",
        )

    record.attempts += 1
    if not verify_otp_hash(email, otp, record.otp_hash):
        if record.attempts >= settings.otp_max_attempts:
            db.delete(record)
        db.commit()
        raise HTTPException(400, "Incorrect OTP.")

    # Phone number is the main unique account key (1 phone = 1 account).
    # Email is strictly for receiving the OTP code and displaying in profile.
    user = db.scalar(select(User).where(User.phone == record.phone))
    if user is not None:
        if user.role != record.role or not user.is_active:
            db.delete(record)
            db.commit()
            raise HTTPException(
                409,
                f"This phone number is already registered as a {user.role}.",
            )
        user.is_phone_verified = True
        # Update stored profile email to the latest OTP email (clear any stale link on another user)
        stale_link = db.scalar(
            select(UserEmail).where(
                UserEmail.email == email, UserEmail.user_id != user.id
            )
        )
        if stale_link is not None:
            db.delete(stale_link)
            db.flush()
        own_link = db.get(UserEmail, user.id)
        if own_link is None:
            db.add(UserEmail(user_id=user.id, email=email))
        else:
            own_link.email = email
    else:
        user = User(
            full_name=record.full_name,
            phone=record.phone,
            role=record.role,
            is_phone_verified=True,
            is_active=True,
        )
        db.add(user)
        db.flush()
        stale_link = db.scalar(select(UserEmail).where(UserEmail.email == email))
        if stale_link is not None:
            db.delete(stale_link)
            db.flush()
        db.add(UserEmail(user_id=user.id, email=email))

    db.delete(record)
    try:
        db.flush()
        credentials = begin_session(db, user)
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(409, "This email or phone number is already registered.")
    except Exception:
        db.rollback()
        raise HTTPException(500, "Account creation failed.")

    if user.role == "driver":
        try:
            from app.api.food import ensure_driver_catalog

            ensure_driver_catalog(db, user)
        except Exception:
            db.rollback()

    return {
        **credentials,
        "message": "Email verified successfully.",
        "phone_verified": True,
    }
