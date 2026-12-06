from datetime import datetime, timezone

from sqlalchemy import (
    BigInteger,
    DateTime,
    ForeignKey,
    Integer,
    JSON,
    String,
    Time,
    UniqueConstraint,
)
from sqlalchemy.orm import Mapped, mapped_column

from app.database import Base


class DriverAvailability(Base):
    __tablename__ = "driver_availability"

    __table_args__ = (
        UniqueConstraint("driver_id", name="uq_driver_availability_driver"),
    )

    id: Mapped[int] = mapped_column(
        Integer,
        primary_key=True,
        autoincrement=True,
    )

    driver_id: Mapped[int] = mapped_column(
        BigInteger,
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )

    status: Mapped[str] = mapped_column(
        String(30),
        default="available",
        nullable=False,
    )

    return_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )

    order_cutoff_label: Mapped[str | None] = mapped_column(
        String(40),
        nullable=True,
    )

    order_cutoff_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True),
        nullable=True,
    )

    daily_cutoffs: Mapped[list | None] = mapped_column(
        JSON,
        nullable=True,
    )

    working_days: Mapped[list] = mapped_column(
        JSON,
        default=lambda: [True] * 7,
        nullable=False,
    )

    start_time: Mapped[object] = mapped_column(
        Time,
        nullable=False,
    )

    end_time: Mapped[object] = mapped_column(
        Time,
        nullable=False,
    )

    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
