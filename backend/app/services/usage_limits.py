from datetime import datetime, timedelta, timezone
import math

from fastapi import HTTPException
from sqlalchemy import DateTime, Integer, String, case, delete, or_, select, update
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.orm import Mapped, Session, mapped_column

from app.database import Base


class UsageLimitError(HTTPException):
    def __init__(self, retry_after_seconds: int, detail: str | None = None):
        retry_after = max(1, int(retry_after_seconds))
        self.retry_after_seconds = retry_after
        super().__init__(
            status_code=429,
            detail=detail or f"Too many requests. Please wait {retry_after}s and try again.",
            headers={"Retry-After": str(retry_after)},
        )


class UsageWindow(Base):
    __tablename__ = "usage_windows"

    scope: Mapped[str] = mapped_column(String(32), primary_key=True)
    subject: Mapped[str] = mapped_column(String(64), primary_key=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    count: Mapped[int] = mapped_column(Integer)


def _remaining_seconds(db: Session, scope: str, subject: str, default_seconds: int) -> int:
    now = datetime.now(timezone.utc)
    exp = db.scalar(
        select(UsageWindow.expires_at).where(
            UsageWindow.scope == scope,
            UsageWindow.subject == subject,
        )
    )
    if exp is None:
        return max(1, default_seconds)
    if exp.tzinfo is None:
        exp = exp.replace(tzinfo=timezone.utc)
    remaining = math.ceil((exp - now).total_seconds())
    return max(1, remaining) if remaining > 0 else 1


def reserve_usage(
    db: Session, scope: str, subject: str, limit: int, seconds: int
) -> None:
    """Reserve one use in the caller's transaction across API workers."""
    now = datetime.now(timezone.utc)
    expires_at = now + timedelta(seconds=seconds)
    dialect_name = db.bind.dialect.name if db.bind is not None else "postgresql"
    insert_fn = sqlite_insert if dialect_name == "sqlite" else pg_insert
    expired = UsageWindow.expires_at <= now
    statement = (
        insert_fn(UsageWindow)
        .values(scope=scope, subject=subject, count=1, expires_at=expires_at)
        .on_conflict_do_update(
            index_elements=[UsageWindow.scope, UsageWindow.subject],
            set_={
                "count": case((expired, 1), else_=UsageWindow.count + 1),
                "expires_at": case((expired, expires_at), else_=UsageWindow.expires_at),
            },
            where=or_(expired, UsageWindow.count < limit),
        )
        .returning(UsageWindow.count)
    )
    if db.scalar(statement) is None:
        retry_after = _remaining_seconds(db, scope, subject, seconds)
        raise UsageLimitError(retry_after_seconds=retry_after)


def release_usage(db: Session, scope: str, subject: str) -> None:
    """Release one reserved slot when an upstream delivery provider fails."""
    db.execute(
        update(UsageWindow)
        .where(
            UsageWindow.scope == scope,
            UsageWindow.subject == subject,
            UsageWindow.count > 1,
        )
        .values(count=UsageWindow.count - 1)
    )
    db.execute(
        delete(UsageWindow).where(
            UsageWindow.scope == scope,
            UsageWindow.subject == subject,
            UsageWindow.count <= 1,
        )
    )
