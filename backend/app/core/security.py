import hashlib
import hmac
import secrets
from datetime import datetime, timedelta, timezone

import jwt
from sqlalchemy.orm import Session

from app.config import settings
from app.models.auth_session import AuthSession


def generate_otp() -> str:
    return f"{secrets.randbelow(1_000_000):06d}"


def hash_otp(phone: str, otp: str) -> str:
    message = f"{phone}:{otp}".encode("utf-8")

    return hmac.new(
        settings.otp_secret.encode("utf-8"),
        message,
        hashlib.sha256,
    ).hexdigest()


def verify_otp_hash(
    phone: str,
    otp: str,
    stored_hash: str,
) -> bool:
    expected = hash_otp(phone, otp)

    return hmac.compare_digest(expected, stored_hash)


def create_access_token(
    user_id: int,
    role: str,
    *,
    session_id: str | None = None,
) -> str:
    now = datetime.now(timezone.utc)
    lifetime = settings.access_token_expire_minutes
    if session_id is not None:
        lifetime = min(lifetime, 15)

    payload = {
        "sub": str(user_id),
        "role": role,
        "iat": now,
        "exp": now + timedelta(minutes=lifetime),
    }
    if session_id is not None:
        payload["sid"] = session_id

    return jwt.encode(
        payload,
        settings.jwt_secret,
        algorithm=settings.jwt_algorithm,
    )


def decode_access_token(token: str, db: Session) -> tuple[int, str]:
    payload = jwt.decode(
        token,
        settings.jwt_secret,
        algorithms=[settings.jwt_algorithm],
        options={"require": ["sub", "role", "exp"]},
    )
    user_id = int(payload["sub"])
    role = payload["role"]
    if "sid" in payload:
        session_id = payload["sid"]
        if not isinstance(session_id, str) or len(session_id) != 32:
            raise jwt.InvalidTokenError()
        session = db.get(AuthSession, session_id)
        if (
            session is None
            or session.user_id != user_id
            or session.revoked_at is not None
            or datetime.now(timezone.utc) >= session.expires_at
        ):
            raise jwt.InvalidTokenError()
    return user_id, role
