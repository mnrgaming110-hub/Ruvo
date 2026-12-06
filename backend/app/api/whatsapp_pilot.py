from datetime import datetime, timedelta, timezone
from hashlib import sha256
from pathlib import Path
import re
import secrets
from typing import Literal
from typing import Annotated
from urllib.parse import urlencode, urlsplit
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, HTTPException, Request
from fastapi.responses import FileResponse, JSONResponse
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from pydantic import BaseModel, Field, StringConstraints
from sqlalchemy import BigInteger, DateTime, ForeignKey, JSON, String, delete, func, select, update
from sqlalchemy.orm import Mapped, Session, mapped_column

from app.api.delivery import get_current_user, get_db
from app.api.food import _effective_driver_status, driver_catalog_sellers, menu_items
from app.config import settings
from app.database import Base
from app.models.driver_availability import DriverAvailability
from app.models.user import User
from app.schemas.auth import EmailOTPVerify
from app.services.auth import verify_email_otp
from app.services.sessions import refresh_session

router = APIRouter(prefix="/pilot")
WEB = Path(__file__).resolve().parent.parent / "pilot_web"
PRIVATE = {"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"}
LINK_ID = re.compile(r"[A-Za-z0-9_-]{24}")
ShortText = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1)]
ACCESS_COOKIE = "ruvo_pilot_access"
REFRESH_COOKIE = "ruvo_pilot_refresh"
bearer = HTTPBearer(auto_error=False)


class GuestRequest(Base):
    __tablename__ = "pilot_guest_requests"

    id: Mapped[str] = mapped_column(String(24), primary_key=True)
    driver_id: Mapped[int] = mapped_column(BigInteger, ForeignKey("users.id"))
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True)
    details: Mapped[dict] = mapped_column(JSON)


class RequestedItem(BaseModel):
    id: int = Field(gt=0)
    quantity: int = Field(gt=0, le=10)
    price: int = Field(ge=0)


class GuestCheckout(BaseModel):
    name: ShortText = Field(max_length=80)
    address: ShortText | None = Field(default=None, max_length=250)
    pickup_stop: ShortText | None = Field(default=None, max_length=100)
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    items: list[RequestedItem] = Field(min_length=1, max_length=15)


class GuestProgress(BaseModel):
    status: Literal["accepted", "ready", "delivered", "declined"]
    fee: int | None = Field(default=None, ge=0, le=10000)
    eta: ShortText | None = Field(default=None, max_length=60)


def pilot_origin() -> str:
    origin = settings.whatsapp_pilot_origin.rstrip("/")
    parsed = urlsplit(origin)
    local = settings.app_env == "development" and parsed.hostname in {"127.0.0.1", "localhost"}
    if (
        not parsed.hostname or parsed.username or parsed.password
        or parsed.path or parsed.query or parsed.fragment
        or (parsed.scheme != "https" and not (local and parsed.scheme == "http"))
    ):
        raise HTTPException(404, "Pilot unavailable.")
    return origin


def pilot_driver(db: Session, driver_id: int) -> User:
    if not settings.whatsapp_pilot_driver_id or driver_id != settings.whatsapp_pilot_driver_id:
        raise HTTPException(404, "This pilot menu is unavailable.")
    pilot_origin()
    driver = db.get(User, driver_id)
    if driver is None or driver.role != "driver" or not driver.is_active or not driver.is_phone_verified:
        raise HTTPException(404, "This pilot menu is unavailable.")
    return driver


def rider_catalog(db: Session, driver_id: int) -> dict:
    driver = pilot_driver(db, driver_id)
    cutoff = settings.whatsapp_pilot_cutoff
    now = datetime.now(timezone.utc)
    local_time = now.astimezone(ZoneInfo("Asia/Colombo")).time()
    past_cutoff = cutoff is not None and local_time >= cutoff.replace(tzinfo=None)
    availability = db.scalar(
        select(DriverAvailability).where(DriverAvailability.driver_id == driver.id)
    )
    status, _ = _effective_driver_status(
        availability.status if availability else None,
        availability.return_at if availability else None,
        now,
    )
    sellers = driver_catalog_sellers(db, driver.id)
    # The customer view already handles scheduled offers and expired prices.
    fields = ("id", "name", "price", "offer_label", "available")
    items = [
        {key: item[key] for key in fields}
        for item in menu_items(db)
        if item["seller_id"] in sellers
    ]
    return {
        "rider": driver.full_name,
        "available": status == "available" and not past_cutoff,
        "closed_reason": "cutoff" if past_cutoff else "rider" if status != "available" else None,
        "cutoff": cutoff.isoformat(timespec="minutes") if cutoff else None,
        "pickup_stops": settings.whatsapp_pilot_pickup_stops,
        "items": items,
    }


def web_asset(filename: str, media_type: str) -> FileResponse:
    return FileResponse(
        WEB / filename,
        media_type=media_type,
        headers={
            **PRIVATE,
            "Content-Security-Policy": (
                "default-src 'none'; script-src 'self'; style-src 'self'; "
                "connect-src 'self'; img-src 'self' https:; "
                "base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
            ),
            "X-Content-Type-Options": "nosniff",
        },
    )


@router.get("/menu/{driver_id}", include_in_schema=False)
def menu_page(driver_id: int, db: Session = Depends(get_db)):
    pilot_driver(db, driver_id)
    return web_asset("index.html", "text/html")


@router.get("/delivery", include_in_schema=False)
def delivery_page():
    pilot_origin()
    return web_asset("index.html", "text/html")


@router.get("/pilot.js", include_in_schema=False)
def script():
    return web_asset("pilot.js", "text/javascript")


@router.get("/pilot.css", include_in_schema=False)
def styles():
    return web_asset("pilot.css", "text/css")


@router.get("/api/menu/{driver_id}")
def public_menu(driver_id: int, db: Session = Depends(get_db)):
    return JSONResponse(rider_catalog(db, driver_id), headers=PRIVATE)


@router.post("/api/menu/{driver_id}/requests")
def submit_request(driver_id: int, data: GuestCheckout, db: Session = Depends(get_db)):
    driver = pilot_driver(db, driver_id)
    catalog = rider_catalog(db, driver_id)
    if not catalog["available"]:
        if catalog["closed_reason"] == "cutoff":
            raise HTTPException(409, "Orders are closed for today.")
        raise HTTPException(409, "The rider is unavailable. Try again later.")
    if data.pickup_stop is not None:
        if data.pickup_stop not in catalog["pickup_stops"]:
            raise HTTPException(422, "Select an available boarding entrance.")
        if data.address is not None or data.latitude is not None or data.longitude is not None:
            raise HTTPException(422, "Choose either boarding pickup or door delivery.")
    elif data.address is None:
        raise HTTPException(422, "Enter a delivery address or choose boarding pickup.")
    if (data.latitude is None) != (data.longitude is None):
        raise HTTPException(422, "Enter both coordinates or use the delivery address.")
    phone = re.sub(r"\D", "", driver.phone)
    if phone.startswith("0") and len(phone) == 10:
        phone = "94" + phone[1:]
    if not re.fullmatch(r"94[1-9]\d{8}", phone):
        raise HTTPException(409, "This rider does not have a valid WhatsApp contact.")
    items = {item["id"]: item for item in catalog["items"]}
    lines = []
    seen = set()
    for line in data.items:
        item = items.get(line.id)
        if line.id in seen or not item or not item["available"] or item["price"] != line.price:
            raise HTTPException(409, "Menu or stock changed. Reload the menu and check your selection.")
        seen.add(line.id)
        lines.append({"name": item["name"], "quantity": line.quantity, "price": item["price"]})
    total = sum(line["price"] * line["quantity"] for line in lines)
    now = datetime.now(timezone.utc)
    db.execute(
        delete(GuestRequest)
        .where(GuestRequest.expires_at <= now)
        .execution_options(synchronize_session="fetch")
    )
    order = GuestRequest(
        id=secrets.token_urlsafe(18), driver_id=driver.id,
        expires_at=now + timedelta(hours=24),
        details={
            **data.model_dump(exclude={"items"}), "items": lines, "subtotal": total
        },
    )
    db.add(order)
    db.commit()
    link = f"{pilot_origin()}/pilot/delivery#{order.id}"
    summary = "\n".join(f"{line['quantity']} × {line['name']}" for line in lines)
    handoff = (
        f"Pickup: {data.pickup_stop}."
        if data.pickup_stop else "Door delivery included."
    )
    text = f"Hi! I'd like to order (RUVO {order.id[:8]}):\n{summary}\nTotal: Rs. {total}.\n{handoff}\nPlease confirm the order.\n{link}"
    return JSONResponse({"whatsapp_url": f"https://wa.me/{phone}?{urlencode({'text': text})}"}, headers=PRIVATE)


def guest_queue(db: Session, driver_id: int) -> list[dict]:
    rows = db.scalars(
        select(GuestRequest)
        .where(GuestRequest.driver_id == driver_id, GuestRequest.expires_at > datetime.now(timezone.utc))
        .order_by(GuestRequest.expires_at.desc())
    )
    return [
        {"id": row.id, "status": row.details.get("status", "pending"), **row.details}
        for row in rows
        if row.details.get("status") != "declined"
    ]


@router.post("/api/rider/requests/{request_id}/status")
def update_guest_request(
    request_id: str,
    progress: GuestProgress,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    pilot_driver(db, user.id)
    row = db.scalar(select(GuestRequest).where(
        GuestRequest.id == request_id, GuestRequest.driver_id == user.id,
        GuestRequest.expires_at > datetime.now(timezone.utc),
    ).with_for_update())
    if row is None:
        raise HTTPException(404, "This request is unavailable or expired.")
    current = row.details.get("status", "pending")
    if current == progress.status:
        return {"success": True, "order": {"id": row.id, **row.details}}
    allowed = {"pending": {"accepted", "declined"}, "accepted": {"ready", "declined"}, "ready": {"delivered", "declined"}}
    if progress.status not in allowed.get(current, set()):
        raise HTTPException(409, "The order changed. Refresh and try again.")
    details = {**row.details, "status": progress.status}
    if progress.status == "accepted":
        details["fee"] = 0
        if progress.eta:
            details["eta"] = progress.eta
    changed = db.execute(
        update(GuestRequest)
        .where(
            GuestRequest.id == row.id, GuestRequest.driver_id == user.id,
            func.coalesce(GuestRequest.details["status"].as_string(), "pending") == current,
        )
        .values(details=details)
        .execution_options(synchronize_session=False)
    )
    if changed.rowcount != 1:
        raise HTTPException(409, "The order changed. Refresh and try again.")
    db.commit()
    return {"success": True, "order": {"id": request_id, **details}}


@router.post("/api/delivery")
def private_delivery(
    data: dict[str, str],
    request: Request,
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer),
    db: Session = Depends(get_db),
):
    order_id = data.get("id", "")
    if not LINK_ID.fullmatch(order_id):
        raise HTTPException(404, "Delivery request unavailable.")
    renewed = None
    if credentials is not None:
        user = get_current_user(credentials, db)
    else:
        access = request.cookies.get(ACCESS_COOKIE)
        try:
            if not access:
                raise HTTPException(401, "Sign in to see delivery details.")
            user = get_current_user(HTTPAuthorizationCredentials(scheme="Bearer", credentials=access), db)
        except HTTPException as error:
            refresh = request.cookies.get(REFRESH_COOKIE)
            if error.status_code != 401 or not refresh or not re.fullmatch(r"[A-Za-z0-9_-]{43}", refresh):
                raise
            rotation = sha256(("ruvo-pilot:" + refresh).encode("ascii")).hexdigest()
            renewed = refresh_session(db, refresh, rotation)
            user = get_current_user(
                HTTPAuthorizationCredentials(scheme="Bearer", credentials=renewed["access_token"]), db
            )
    if user.role != "driver":
        raise HTTPException(404, "Delivery request unavailable.")
    pilot_driver(db, user.id)
    order = db.get(GuestRequest, order_id)
    if order is None or order.driver_id != user.id:
        raise HTTPException(404, "Delivery request unavailable.")
    expiry = order.expires_at
    if expiry.tzinfo is None:
        expiry = expiry.replace(tzinfo=timezone.utc)
    if expiry <= datetime.now(timezone.utc):
        db.delete(order)
        db.commit()
        raise HTTPException(404, "Delivery request expired.")
    response = JSONResponse(order.details, headers=PRIVATE)
    if renewed:
        set_browser_session(response, renewed)
    return response


def set_browser_session(response: JSONResponse, auth: dict) -> None:
    for cookie, key, lifetime in (
        (ACCESS_COOKIE, "access_token", 15 * 60),
        (REFRESH_COOKIE, "refresh_token", 7 * 24 * 60 * 60),
    ):
        response.set_cookie(
            cookie, auth[key], max_age=lifetime, path="/pilot/api",
            httponly=True, secure=pilot_origin().startswith("https:"),
            samesite="strict",
        )


@router.post("/api/rider-login")
def rider_login(data: EmailOTPVerify, db: Session = Depends(get_db)):
    pilot_origin()
    auth = verify_email_otp(db, email=data.email, otp=data.otp)
    pilot_driver(db, auth["user_id"])
    response = JSONResponse({"success": True}, headers=PRIVATE)
    set_browser_session(response, auth)
    return response
