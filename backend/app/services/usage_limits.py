from datetime import datetime, timedelta, timezone

from fastapi import HTTPException
from sqlalchemy import DateTime, Integer, String, case, or_
from sqlalchemy.dialects.postgresql import insert as pg_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.orm import Mapped, Session, mapped_column

from app.database import Base


class UsageWindow(Base):
    __tablename__ = "usage_windows"

    scope: Mapped[str] = mapped_column(String(32), primary_key=True)
    subject: Mapped[str] = mapped_column(String(64), primary_key=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    count: Mapped[int] = mapped_column(Integer)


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
        raise HTTPException(429, "Too many requests. Try again later.")
