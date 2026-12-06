from datetime import datetime, timedelta, timezone
from typing import Annotated

import jwt

from fastapi import (
    APIRouter,
    Depends,
    HTTPException,
)
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from pydantic import BaseModel, Field, StringConstraints

from app.core.security import decode_access_token
from app.database import SessionLocal
from app.models.user import User
from app.models.driver_availability import DriverAvailability
from app.schemas.availability import AvailabilityUpdate


router = APIRouter(
    prefix="/api/driver",
    tags=["RUVO Driver Availability"],
)

security = HTTPBearer()


def get_db():
    db = SessionLocal()

    try:
        yield db
    finally:
        db.close()


def get_current_driver(
    credentials: HTTPAuthorizationCredentials = Depends(security),
    db: Session = Depends(get_db),
):
    try:
        user_id, role = decode_access_token(credentials.credentials, db)

    except (jwt.InvalidTokenError, KeyError, TypeError, ValueError):
        raise HTTPException(
            status_code=401,
            detail="Invalid or expired authentication token.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if role != "driver":
        raise HTTPException(
            status_code=403,
            detail="Only registered riders can change availability.",
        )

    driver = db.get(User, user_id)

    if (
        not driver
        or driver.role != "driver"
        or not driver.is_active
        or not driver.is_phone_verified
    ):
        raise HTTPException(
            status_code=403,
            detail="Rider account is inactive or unverified.",
        )

    return driver


def get_or_create_availability(db, driver_id):
    record = db.scalar(
        select(DriverAvailability).where(
            DriverAvailability.driver_id == driver_id
        )
    )

    if record is None:
        record = DriverAvailability(
            driver_id=driver_id,
            status="available",
            working_days=[True] * 7,
            start_time=datetime.strptime("08:00", "%H:%M").time(),
            end_time=datetime.strptime("20:00", "%H:%M").time(),
        )

        db.add(record)
        try:
            db.commit()
            db.refresh(record)
        except IntegrityError:
            db.rollback()
            record = db.scalar(
                select(DriverAvailability).where(
                    DriverAvailability.driver_id == driver_id
                )
            )

    return record


def restore_expired_availability(db, record):
    if (
        record.status in ("unavailable", "break_time")
        and record.return_at is not None
    ):
        return_at = record.return_at

        if return_at.tzinfo is None:
            return_at = return_at.replace(tzinfo=timezone.utc)

        if datetime.now(timezone.utc) >= return_at:
            record.status = "available"
            record.return_at = None
            db.commit()
            db.refresh(record)

    return record


SL_TZ = timezone(timedelta(hours=5, minutes=30))


def resolve_effective_cutoff(
    manual_label: str | None,
    manual_cutoff_at: datetime | None,
    daily_cutoffs: list | None,
    now_utc: datetime,
) -> tuple[str | None, datetime | None]:
    """Return active (label, cutoff_utc).

    Priority:
    1. Explicit one-off manual cutoff (if still set; keeps expired manual cutoff
       until cleared or superseded so manual close is respected).
    2. Enabled auto-repeating daily cutoffs (Sri Lanka UTC+05:30): picks today's
       next upcoming enabled cutoff; if all enabled slots for today have passed,
       returns today's last passed slot so orders auto-close until tomorrow.
    """
    if manual_cutoff_at is not None:
        mt = (
            manual_cutoff_at
            if manual_cutoff_at.tzinfo is not None
            else manual_cutoff_at.replace(tzinfo=timezone.utc)
        )
        return manual_label, mt

    if not daily_cutoffs:
        return None, None

    now_local = now_utc.astimezone(SL_TZ)
    parsed_slots: list[tuple[datetime, str]] = []
    for raw in daily_cutoffs:
        if not isinstance(raw, dict) or not raw.get("enabled", False):
            continue
        hhmm = str(raw.get("cutoff") or "").strip()
        if ":" not in hhmm:
            continue
        try:
            hh, mm = (int(p) for p in hhmm.split(":", 1))
            if not (0 <= hh <= 23 and 0 <= mm <= 59):
                continue
        except ValueError:
            continue
        slot_local = now_local.replace(hour=hh, minute=mm, second=0, microsecond=0)
        slot_utc = slot_local.astimezone(timezone.utc)
        label = str(raw.get("label") or "Meal").strip()[:40] or "Meal"
        parsed_slots.append((slot_utc, label))

    if not parsed_slots:
        return None, None

    parsed_slots.sort(key=lambda s: s[0])
    for slot_utc, label in parsed_slots:
        if slot_utc > now_utc:
            return label, slot_utc
    # Support overnight schedules (e.g. evening 20:00 + late-night 00:30 next morning)
    early_morning = [
        (slot_utc, label)
        for slot_utc, label in parsed_slots
        if slot_utc.astimezone(SL_TZ).hour < 4
    ]
    if early_morning and now_local.hour >= 18:
        next_utc, next_label = early_morning[0]
        return next_label, next_utc + timedelta(days=1)
    # All enabled slots for today have passed -> return last slot so orders stay closed until midnight reset.
    last_utc, last_label = parsed_slots[-1]
    return last_label, last_utc


def response_data(record):
    now_utc = datetime.now(timezone.utc)
    daily = getattr(record, "daily_cutoffs", None) or []
    eff_label, eff_cutoff = resolve_effective_cutoff(
        getattr(record, "order_cutoff_label", None),
        getattr(record, "order_cutoff_at", None),
        daily,
        now_utc,
    )
    return {
        "success": True,
        "driver_id": record.driver_id,
        "status": record.status,
        "return_at": record.return_at,
        "order_cutoff_label": eff_label,
        "order_cutoff_at": eff_cutoff,
        "daily_cutoffs": daily,
        "working_days": record.working_days,
        "start_time": record.start_time,
        "end_time": record.end_time,
        "updated_at": record.updated_at,
    }


class DailyCutoffSlot(BaseModel):
    label: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=40)]
    cutoff: str = Field(pattern=r"^\d{2}:\d{2}$")
    enabled: bool = True


class DailyCutoffsUpdate(BaseModel):
    slots: list[DailyCutoffSlot] = Field(default_factory=list, max_length=6)


@router.post("/daily-cutoffs")
def update_driver_daily_cutoffs(
    data: DailyCutoffsUpdate,
    driver: User = Depends(get_current_driver),
    db: Session = Depends(get_db),
):
    record = get_or_create_availability(db, driver.id)
    cleaned = []
    for s in data.slots:
        hh, mm = (int(p) for p in s.cutoff.split(":", 1))
        if not (0 <= hh <= 23 and 0 <= mm <= 59):
            raise HTTPException(400, f"Invalid time '{s.cutoff}'. Use HH:MM (00:00-23:59).")
        cleaned.append(
            {"label": s.label.strip()[:40], "cutoff": f"{hh:02d}:{mm:02d}", "enabled": bool(s.enabled)}
        )
    record.daily_cutoffs = cleaned
    # Clear one-off manual cutoff so the new daily auto-schedule takes effect immediately.
    record.order_cutoff_label = None
    record.order_cutoff_at = None
    if any(s["enabled"] for s in cleaned):
        record.status = "available"
        record.return_at = None
    record.updated_at = datetime.now(timezone.utc)
    try:
        db.commit()
        db.refresh(record)
    except Exception:
        db.rollback()
        raise HTTPException(500, "Unable to save daily cutoffs.")
    return response_data(record)


class OrderCutoffUpdate(BaseModel):
    label: str | None = Field(default=None, max_length=40)
    cutoff_at: datetime | None = None


@router.post("/cutoff")
def update_driver_order_cutoff(
    data: OrderCutoffUpdate,
    driver: User = Depends(get_current_driver),
    db: Session = Depends(get_db),
):
    record = get_or_create_availability(db, driver.id)
    if data.cutoff_at is None:
        record.order_cutoff_label = None
        record.order_cutoff_at = None
    else:
        cutoff = data.cutoff_at
        if cutoff.tzinfo is None or cutoff.utcoffset() is None:
            raise HTTPException(
                status_code=422,
                detail="Order cutoff time must include a timezone offset (e.g. Z or +05:30).",
            )
        cutoff = cutoff.astimezone(timezone.utc)
        if cutoff <= datetime.now(timezone.utc):
            raise HTTPException(
                status_code=400,
                detail="Order cutoff time must be in the future.",
            )
        label = (data.label or "Meal Batch").strip()[:40] or "Meal Batch"
        record.order_cutoff_label = label
        record.order_cutoff_at = cutoff
        record.status = "available"
        record.return_at = None
    record.updated_at = datetime.now(timezone.utc)
    try:
        db.commit()
        db.refresh(record)
    except Exception:
        db.rollback()
        raise HTTPException(
            status_code=500,
            detail="Unable to update order cutoff.",
        )
    return response_data(record)


@router.get("/availability")
def get_driver_availability(
    driver: User = Depends(get_current_driver),
    db: Session = Depends(get_db),
):
    record = get_or_create_availability(db, driver.id)

    record = restore_expired_availability(db, record)

    return response_data(record)


@router.put("/availability")
@router.post("/availability")
def update_driver_availability(
    data: AvailabilityUpdate,
    driver: User = Depends(get_current_driver),
    db: Session = Depends(get_db),
):
    record = get_or_create_availability(db, driver.id)

    record = restore_expired_availability(db, record)

    return_at = data.return_at if data.status in ("break_time", "unavailable") else None
    if return_at is not None and return_at.tzinfo is None:
        return_at = return_at.replace(tzinfo=timezone.utc)

    if return_at and return_at <= datetime.now(timezone.utc):
        raise HTTPException(
            status_code=400,
            detail="Return time must be in the future.",
        )

    record.status = data.status
    record.return_at = return_at
    if data.status == "available" and record.order_cutoff_at is not None:
        ct = (
            record.order_cutoff_at.astimezone(timezone.utc)
            if record.order_cutoff_at.tzinfo is not None
            else record.order_cutoff_at.replace(tzinfo=timezone.utc)
        )
        if ct <= datetime.now(timezone.utc):
            record.order_cutoff_at = None
            record.order_cutoff_label = None
    record.working_days = data.working_days
    record.start_time = data.start_time
    record.end_time = data.end_time
    record.updated_at = datetime.now(timezone.utc)

    try:
        db.commit()
        db.refresh(record)

    except Exception:
        db.rollback()
        raise HTTPException(
            status_code=500,
            detail="Unable to update rider availability.",
        )

    return response_data(record)
