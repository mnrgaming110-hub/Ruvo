import base64
import hashlib
import hmac
import re
import secrets
from datetime import datetime, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy import or_, select
from sqlalchemy.orm import Session

from app.config import settings
from app.core.security import create_access_token
from app.models.auth_session import AuthSession
from app.models.driver_availability import DriverAvailability
from app.models.user import User
from app.models.email_auth import UserEmail


INACTIVITY_LIMIT = timedelta(days=90)
ROTATION_GRACE = timedelta(seconds=20)


def token_hash(token: str) -> str:
    return hashlib.sha256(token.encode("ascii")).hexdigest()


def credentials_response(
    user: User, session_id: str, refresh_token: str, email: str | None = None
) -> dict:
    return {
        "success": True,
        "access_token": create_access_token(user.id, user.role, session_id=session_id),
        "refresh_token": refresh_token,
        "token_type": "bearer",
        "user_id": user.id,
        "full_name": user.full_name,
        "phone": user.phone,
        "email": email,
        "role": user.role,
    }


def _user_email(db: Session, user_id: int) -> str | None:
    link = db.get(UserEmail, user_id)
    return link.email if link is not None else None


def begin_session(db: Session, user: User) -> dict:
    refresh_token = secrets.token_urlsafe(32)
    session_id = secrets.token_hex(16)
    now = datetime.now(timezone.utc)
    db.add(
        AuthSession(
            id=session_id,
            user_id=user.id,
            token_hash=token_hash(refresh_token),
            expires_at=now + INACTIVITY_LIMIT,
        )
    )
    # When a rider logs back in, restore availability from logged_out so their
    # saved menu immediately reappears on both Rider and Customer apps.
    if user.role == "driver":
        avail = db.scalar(
            select(DriverAvailability).where(DriverAvailability.driver_id == user.id)
        )
        if avail is not None and avail.status == "logged_out":
            avail.status = "available"
            avail.return_at = None
            avail.updated_at = now
    return credentials_response(
        user, session_id, refresh_token, email=_user_email(db, user.id)
    )


def get_refresh_session(db: Session, refresh_token: str) -> tuple[AuthSession | None, str]:
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", refresh_token):
        return None, ""
    digest = token_hash(refresh_token)
    auth_session = db.scalar(
        select(AuthSession)
        .where(
            or_(
                AuthSession.token_hash == digest,
                AuthSession.previous_token_hash == digest,
            )
        )
        .with_for_update()
    )
    return auth_session, digest


def rotation_token(refresh_token: str, rotation_id: str) -> str:
    # Recover the result of a lost rotation response without storing plaintext.
    message = f"ruvo-session-rotation\0{refresh_token}\0{rotation_id}".encode("ascii")
    digest = hmac.digest(settings.jwt_secret.encode(), message, "sha256")
    return base64.urlsafe_b64encode(digest).decode("ascii").rstrip("=")


def refresh_session(
    db: Session, refresh_token: str, rotation_id: str | None = None
) -> dict:
    if rotation_id is not None and not re.fullmatch(r"[A-Za-z0-9_-]{32,80}", rotation_id):
        raise HTTPException(400, "Invalid session rotation identifier.")
    auth_session, digest = get_refresh_session(db, refresh_token)
    now = datetime.now(timezone.utc)
    invalid = HTTPException(401, "Your session expired. Sign in again.")
    expires_at = auth_session.expires_at if auth_session is not None else None
    if expires_at is not None and expires_at.tzinfo is None:
        expires_at = expires_at.replace(tzinfo=timezone.utc)
    if auth_session is None or auth_session.revoked_at or (expires_at is not None and now >= expires_at):
        raise invalid
    user = db.get(User, auth_session.user_id)
    if not user or not user.is_active or not user.is_phone_verified:
        auth_session.revoked_at = now
        db.commit()
        raise invalid

    rotation_hash = token_hash(rotation_id) if rotation_id is not None else None
    replacement = (
        rotation_token(refresh_token, rotation_id)
        if rotation_id is not None
        else secrets.token_urlsafe(32)
    )
    if digest == auth_session.previous_token_hash:
        if rotation_hash is not None and rotation_hash == auth_session.last_rotation_hash:
            if not hmac.compare_digest(token_hash(replacement), auth_session.token_hash):
                raise invalid
            return credentials_response(user, auth_session.id, replacement)
        rotated_at = auth_session.rotated_at
        if rotated_at is not None and rotated_at.tzinfo is None:
            rotated_at = rotated_at.replace(tzinfo=timezone.utc)
        if rotated_at is not None and now - rotated_at <= ROTATION_GRACE:
            raise HTTPException(409, "This session was just refreshed.")
        auth_session.revoked_at = now
        db.commit()
        raise invalid

    payload = credentials_response(user, auth_session.id, replacement)
    auth_session.previous_token_hash = digest
    auth_session.token_hash = token_hash(replacement)
    auth_session.last_rotation_hash = rotation_hash
    auth_session.rotated_at = now
    auth_session.expires_at = now + INACTIVITY_LIMIT
    db.commit()
    return payload


def revoke_session(db: Session, refresh_token: str) -> dict:
    auth_session, _ = get_refresh_session(db, refresh_token)
    if auth_session is not None and auth_session.revoked_at is None:
        now = datetime.now(timezone.utc)
        auth_session.revoked_at = now
        user = db.get(User, auth_session.user_id)
        if user is not None and user.role == "driver":
            avail = db.scalar(
                select(DriverAvailability).where(DriverAvailability.driver_id == user.id)
            )
            if avail is None:
                avail = DriverAvailability(
                    driver_id=user.id,
                    status="logged_out",
                    return_at=None,
                    working_days=[True] * 7,
                    start_time=datetime.strptime("08:00", "%H:%M").time(),
                    end_time=datetime.strptime("20:00", "%H:%M").time(),
                    updated_at=now,
                )
                db.add(avail)
            else:
                avail.status = "logged_out"
                avail.return_at = None
                avail.updated_at = now
        db.commit()
    return {"success": True}
