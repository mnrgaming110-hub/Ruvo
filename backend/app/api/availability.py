from datetime import datetime, timezone

import jwt

from fastapi import (
    APIRouter,
    Depends,
    HTTPException,
)
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.config import settings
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
        payload = jwt.decode(
            credentials.credentials,
            settings.jwt_secret,
            algorithms=[settings.jwt_algorithm],
        )

        user_id = int(payload["sub"])
        role = payload.get("role")

    except (jwt.InvalidTokenError, KeyError, TypeError, ValueError):
        raise HTTPException(
            status_code=401,
            detail="Invalid or expired authentication token.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    if role != "driver":
        raise HTTPException(
            status_code=403,
            detail="Only registered drivers can change availability.",
        )

    driver = db.get(User, user_id)

    if not driver or not driver.is_active or not driver.is_phone_verified:
        raise HTTPException(
            status_code=403,
            detail="Driver account is inactive or unverified.",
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
        db.commit()
        db.refresh(record)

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


def response_data(record):
    return {
        "success": True,
        "driver_id": record.driver_id,
        "status": record.status,
        "return_at": record.return_at,
        "working_days": record.working_days,
        "start_time": record.start_time,
        "end_time": record.end_time,
        "updated_at": record.updated_at,
    }


@router.get("/availability")
def get_driver_availability(
    driver: User = Depends(get_current_driver),
    db: Session = Depends(get_db),
):
    record = get_or_create_availability(db, driver.id)

    record = restore_expired_availability(db, record)

    return response_data(record)


@router.put("/availability")
def update_driver_availability(
    data: AvailabilityUpdate,
    driver: User = Depends(get_current_driver),
    db: Session = Depends(get_db),
):
    record = get_or_create_availability(db, driver.id)

    record = restore_expired_availability(db, record)

    # Do not allow a driver to change availability while an
    # accepted delivery is being handled. This restriction will
    # be replaced with active-delivery-aware handling when the
    # delivery workflow is implemented.

    if data.return_at and data.return_at <= datetime.now(timezone.utc):
        raise HTTPException(
            status_code=400,
            detail="Return time must be in the future.",
        )

    record.status = data.status
    record.return_at = data.return_at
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
            detail="Unable to update driver availability.",
        )

    return response_data(record)
