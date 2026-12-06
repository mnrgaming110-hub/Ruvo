from datetime import datetime, timezone

from sqlalchemy import BigInteger, DateTime, Float, ForeignKey, String, Text, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.database import Base


class FoodItem(Base):
    __tablename__ = "food_items"

    id: Mapped[int] = mapped_column(primary_key=True)
    seller_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("users.id"), index=True
    )
    name: Mapped[str] = mapped_column(String(120))
    price: Mapped[int]
    original_price: Mapped[int | None] = mapped_column(nullable=True)
    offer_label: Mapped[str | None] = mapped_column(String(40), nullable=True)
    offer_starts_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    offer_expires_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    photo: Mapped[str] = mapped_column(Text)
    available: Mapped[bool] = mapped_column(default=True)
    pickup_address: Mapped[str] = mapped_column(String(500))


class FoodOrder(Base):
    __tablename__ = "food_orders"
    __table_args__ = (
        UniqueConstraint("customer_id", "request_key", name="uq_food_order_request"),
    )

    id: Mapped[int] = mapped_column(primary_key=True)
    customer_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("users.id"), index=True
    )
    seller_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("users.id"), index=True
    )
    driver_id: Mapped[int | None] = mapped_column(
        BigInteger, ForeignKey("users.id"), index=True
    )
    address: Mapped[str] = mapped_column(String(500))
    pickup_address: Mapped[str] = mapped_column(String(500))
    latitude: Mapped[float | None] = mapped_column(Float)
    longitude: Mapped[float | None] = mapped_column(Float)
    request_key: Mapped[str | None] = mapped_column(String(80))
    status: Mapped[str] = mapped_column(String(20), default="pending")
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=lambda: datetime.now(timezone.utc)
    )
    lines: Mapped[list["FoodOrderLine"]] = relationship(
        cascade="all, delete-orphan", order_by="FoodOrderLine.id"
    )


class FoodOrderLine(Base):
    __tablename__ = "food_order_lines"

    id: Mapped[int] = mapped_column(primary_key=True)
    order_id: Mapped[int] = mapped_column(ForeignKey("food_orders.id"), index=True)
    item_id: Mapped[int] = mapped_column(ForeignKey("food_items.id"), index=True)
    name: Mapped[str] = mapped_column(String(120))
    price: Mapped[int]
    quantity: Mapped[int]


class DriverCatalogGrant(Base):
    __tablename__ = "driver_catalog_grants"

    driver_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )
    seller_id: Mapped[int] = mapped_column(
        BigInteger, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True
    )


class FoodOrderLocation(Base):
    __tablename__ = "food_order_locations"

    order_id: Mapped[int] = mapped_column(
        ForeignKey("food_orders.id", ondelete="CASCADE"), primary_key=True
    )
    latitude: Mapped[float] = mapped_column(Float)
    longitude: Mapped[float] = mapped_column(Float)
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
