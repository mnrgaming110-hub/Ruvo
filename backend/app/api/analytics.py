from datetime import datetime, timedelta, timezone
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field
from sqlalchemy import func, select
from sqlalchemy.orm import Session

from app.api.delivery import get_current_user, get_db
from app.config import settings
from app.models.analytics import AnalyticsEvent, ServerErrorEvent
from app.models.user import User

router = APIRouter(prefix="/api/analytics", tags=["Analytics"])

AllowedEventName = Literal[
    "page_view",
    "landing_cta_click",
    "menu_search",
    "add_to_cart",
    "checkout_started",
    "order_placed",
    "whatsapp_share",
    "onboarding_step",
]


class AnalyticsEventInput(BaseModel):
    event_name: AllowedEventName
    role: str = Field(default="web", max_length=24)
    path: str = Field(default="/", max_length=160)
    driver_id: int | None = Field(default=None, gt=0)
    meta: str = Field(default="", max_length=240)


@router.post("/event")
def record_analytics_event(
    payload: AnalyticsEventInput,
    db: Session = Depends(get_db),
):
    """Record a lightweight, privacy-safe product analytics event in PostgreSQL."""
    event = AnalyticsEvent(
        event_name=payload.event_name,
        role=(payload.role.strip() or "web")[:24],
        path=(payload.path.strip() or "/")[:160],
        driver_id=payload.driver_id,
        meta=payload.meta.strip()[:240],
    )
    db.add(event)
    db.commit()
    return {"success": True}


@router.get("/summary")
def analytics_summary(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Return 24h and 7d product analytics counts for authorized riders/admins."""
    if user.role not in {"driver", "admin"} and settings.app_env != "development":
        raise HTTPException(status_code=403, detail="Rider or admin access required.")

    now = datetime.now(timezone.utc)
    cutoff_24h = now - timedelta(hours=24)
    cutoff_7d = now - timedelta(days=7)

    rows_24h = db.execute(
        select(AnalyticsEvent.event_name, func.count(AnalyticsEvent.id))
        .where(AnalyticsEvent.created_at >= cutoff_24h)
        .group_by(AnalyticsEvent.event_name)
    ).all()
    rows_7d = db.execute(
        select(AnalyticsEvent.event_name, func.count(AnalyticsEvent.id))
        .where(AnalyticsEvent.created_at >= cutoff_7d)
        .group_by(AnalyticsEvent.event_name)
    ).all()

    recent_errors = db.scalars(
        select(ServerErrorEvent)
        .where(ServerErrorEvent.created_at >= cutoff_24h)
        .order_by(ServerErrorEvent.created_at.desc())
        .limit(10)
    ).all()

    return {
        "success": True,
        "last_24h": {name: int(cnt) for name, cnt in rows_24h},
        "last_7d": {name: int(cnt) for name, cnt in rows_7d},
        "server_errors_24h": [
            {
                "method": e.method,
                "path": e.path,
                "error_type": e.error_type,
                "status_code": e.status_code,
                "created_at": e.created_at.isoformat() if e.created_at else None,
            }
            for e in recent_errors
        ],
        "ga4_enabled": bool(settings.ga_measurement_id.strip()),
    }
