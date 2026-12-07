import ipaddress

from fastapi import APIRouter, Depends, Request, Response
from sqlalchemy.orm import Session

from app.database import SessionLocal
from app.schemas.auth import (
    EmailOTPRequest,
    EmailOTPVerify,
    OTPRequest,
    OTPVerify,
    PasswordLoginRequest,
    PasswordRegisterRequest,
    RefreshRequest,
)

from app.services.auth import (
    login_with_password,
    register_with_password,
    request_email_otp,
    request_otp,
    verify_email_otp,
    verify_registration_otp,
)
from app.services.sessions import refresh_session, revoke_session


router = APIRouter(
    prefix="/api/auth",
    tags=["RUVO Authentication"],
)


_TRUSTED_PROXY_NETS = (
    ipaddress.ip_network("127.0.0.0/8"),
    ipaddress.ip_network("10.0.0.0/8"),
    ipaddress.ip_network("172.16.0.0/12"),
    ipaddress.ip_network("192.168.0.0/16"),
    ipaddress.ip_network("::1/128"),
    ipaddress.ip_network("fc00::/7"),
)


def _is_trusted_proxy(host: str) -> bool:
    if not host:
        return False
    try:
        addr = ipaddress.ip_address(host)
        return any(addr in net for net in _TRUSTED_PROXY_NETS)
    except ValueError:
        return False


def _client_ip(request: Request) -> str:
    peer = (request.client.host if request.client else "").strip()
    if not _is_trusted_proxy(peer):
        return peer[:64]
    cf_ip = request.headers.get("cf-connecting-ip", "").strip()
    if cf_ip:
        return cf_ip[:64]
    xff = request.headers.get("x-forwarded-for", "").strip()
    if xff:
        hops = [part.strip() for part in xff.split(",") if part.strip()]
        for hop in reversed(hops):
            if not _is_trusted_proxy(hop):
                return hop[:64]
        if hops:
            return hops[0][:64]
    real_ip = request.headers.get("x-real-ip", "").strip()
    if real_ip:
        return real_ip[:64]
    return peer[:64]


def get_db():
    db = SessionLocal()

    try:
        yield db

    finally:
        db.close()


@router.post("/request-otp")
async def request_registration_otp(
    data: OTPRequest,
    request: Request,
    db: Session = Depends(get_db),
):
    return await request_otp(
        db=db,
        full_name=data.full_name,
        phone=data.phone,
        role=data.role,
        requester=_client_ip(request),
    )


@router.post("/verify-otp")
def verify_registration(
    data: OTPVerify,
    response: Response,
    db: Session = Depends(get_db),
):
    response.headers["Cache-Control"] = "no-store"
    return verify_registration_otp(
        db=db,
        phone=data.phone,
        otp=data.otp,
    )


@router.post("/refresh")
def refresh_auth(
    data: RefreshRequest,
    response: Response,
    db: Session = Depends(get_db),
):
    response.headers["Cache-Control"] = "no-store"
    return refresh_session(
        db,
        data.refresh_token.get_secret_value(),
        data.rotation_id.get_secret_value() if data.rotation_id is not None else None,
    )


@router.post("/logout")
def logout_auth(data: RefreshRequest, db: Session = Depends(get_db)):
    return revoke_session(db, data.refresh_token.get_secret_value())


@router.post("/register-password")
def register_password_auth(
    data: PasswordRegisterRequest,
    request: Request,
    response: Response,
    db: Session = Depends(get_db),
):
    response.headers["Cache-Control"] = "no-store"
    return register_with_password(
        db=db,
        full_name=data.full_name,
        phone=data.phone,
        password=data.password.get_secret_value(),
        role=data.role,
        requester=_client_ip(request),
    )


@router.post("/login-password")
def login_password_auth(
    data: PasswordLoginRequest,
    request: Request,
    response: Response,
    db: Session = Depends(get_db),
):
    response.headers["Cache-Control"] = "no-store"
    return login_with_password(
        db=db,
        phone=data.phone,
        password=data.password.get_secret_value(),
        role=data.role,
        requester=_client_ip(request),
    )


@router.post("/request-email-otp")
async def request_email_registration_otp(
    data: EmailOTPRequest,
    request: Request,
    db: Session = Depends(get_db),
):
    return await request_email_otp(
        db=db,
        full_name=data.full_name,
        email=data.email,
        phone=data.phone,
        role=data.role,
        requester=_client_ip(request),
        mode=data.mode,
    )


@router.post("/verify-email-otp")
def verify_email_registration(
    data: EmailOTPVerify,
    response: Response,
    db: Session = Depends(get_db),
):
    response.headers["Cache-Control"] = "no-store"
    return verify_email_otp(
        db=db,
        email=data.email,
        otp=data.otp,
    )
