from datetime import datetime, timezone
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import delete, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from app.api.delivery import get_current_user, get_db
from app.models.device_token import DevicePushToken
from app.models.user import User
from app.services.web_push import PREFIX, parse_subscription

router = APIRouter(prefix="/api/devices", tags=["Devices"])


class FCMTokenInput(BaseModel):
    token: str = Field(min_length=20, max_length=512)
    platform: Literal["android", "ios", "web"] = "android"
    role: str | None = Field(default=None, max_length=24)


class FCMTokenDeleteInput(BaseModel):
    token: str = Field(min_length=20, max_length=512)


@router.post("/fcm-token")
def register_fcm_token(
    data: FCMTokenInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if data.platform == "web" or data.token.startswith(PREFIX):
        if data.platform != "web" or user.role not in ("customer", "driver"):
            raise HTTPException(400, "Invalid web push registration")
        try:
            parse_subscription(data.token)
        except ValueError as exc:
            raise HTTPException(400, "Invalid web push subscription") from exc
    now = datetime.now(timezone.utc)
    existing = db.scalar(
        select(DevicePushToken).where(DevicePushToken.token == data.token)
    )
    if existing is None:
        db.add(
            DevicePushToken(
                user_id=user.id,
                role=user.role,
                platform=data.platform,
                token=data.token,
                updated_at=now,
            )
        )
        try:
            db.commit()
        except IntegrityError:
            db.rollback()
            existing = db.scalar(
                select(DevicePushToken).where(DevicePushToken.token == data.token)
            )
            if existing is not None:
                existing.user_id = user.id
                existing.role = user.role
                existing.platform = data.platform
                existing.updated_at = now
                db.commit()
    else:
        existing.user_id = user.id
        existing.role = user.role
        existing.platform = data.platform
        existing.updated_at = now
        db.commit()
    return {"success": True}


@router.post("/fcm-token/unregister")
@router.delete("/fcm-token")
def unregister_fcm_token(
    data: FCMTokenDeleteInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    db.execute(
        delete(DevicePushToken).where(
            DevicePushToken.token == data.token,
            DevicePushToken.user_id == user.id,
        )
    )
    db.commit()
    return {"success": True}
