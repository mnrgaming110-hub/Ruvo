from datetime import datetime, timezone

from sqlalchemy import DateTime, ForeignKey, Integer, String
from sqlalchemy.orm import Mapped, mapped_column

from app.database import Base


class FoodOrderExtra(Base):
    """Stores cooking notes, delivery fee, and 5-star customer ratings for food orders."""

    __tablename__ = "food_order_extras"

    order_id: Mapped[int] = mapped_column(
        ForeignKey("food_orders.id", ondelete="CASCADE"), primary_key=True
    )
    note: Mapped[str | None] = mapped_column(String(300), nullable=True)
    delivery_fee: Mapped[int] = mapped_column(Integer, default=250)
    rating: Mapped[int | None] = mapped_column(Integer, nullable=True)
    review: Mapped[str | None] = mapped_column(String(300), nullable=True)
    rated_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)


class FoodOrderAlert(Base):
    """Stores rider/hotel out-of-stock updates or cancellation reasons shown to customers."""

    __tablename__ = "food_order_alerts"

    order_id: Mapped[int] = mapped_column(
        ForeignKey("food_orders.id", ondelete="CASCADE"), primary_key=True
    )
    message: Mapped[str] = mapped_column(String(300), nullable=False)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
        nullable=False,
    )
