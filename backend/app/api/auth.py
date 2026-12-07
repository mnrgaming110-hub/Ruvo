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
    ipaddress.ip_network("100.64.0.0/10"),
    ipaddress.ip_network("172.16.0.0/12"),
    ipaddress.ip_network("192.168.0.0/16"),
    ipaddress.ip_network("::1/128"),
    ipaddress.ip_network("fc00::/7"),
    ipaddress.ip_network("fe80::/10"),
)


def _parse_ip(raw: str) -> ipaddress.IPv4Address | ipaddress.IPv6Address | None:
    candidate = raw.strip()
    if not candidate:
        return None
    try:
        addr = ipaddress.ip_address(candidate)
        if addr.version == 6 and addr.ipv4_mapped:
            addr = addr.ipv4_mapped
        return addr
    except ValueError:
        return None


def _is_trusted_proxy(host: str) -> bool:
    addr = _parse_ip(host)
    if addr is None:
        return False
    return any(addr in net for net in _TRUSTED_PROXY_NETS)


def _client_ip(request: Request) -> str:
    peer = (request.client.host if request.client else "").strip()
    if not _is_trusted_proxy(peer):
        return peer[:64]
    cf_addr = _parse_ip(request.headers.get("cf-connecting-ip", ""))
    if cf_addr is not None and not _is_trusted_proxy(str(cf_addr)):
        return str(cf_addr)[:64]
    xff = request.headers.get("x-forwarded-for", "").strip()
    if xff:
        valid_hops: list[str] = []
        for part in xff.split(","):
            hop_addr = _parse_ip(part)
            if hop_addr is not None:
                valid_hops.append(str(hop_addr))
        for hop in valid_hops:
            if not _is_trusted_proxy(hop):
                return hop[:64]
        if valid_hops:
            return valid_hops[0][:64]
    real_addr = _parse_ip(request.headers.get("x-real-ip", ""))
    if real_addr is not None:
        return str(real_addr)[:64]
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
