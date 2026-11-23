import base64
import binascii
import hmac
from typing import Annotated, Literal

from fastapi import APIRouter, Depends, HTTPException, Path, Response
from pydantic import BaseModel, Field, StringConstraints, field_validator, model_validator
from sqlalchemy import and_, func, or_, select
from sqlalchemy.orm import Session, defer, selectinload

from app.api.delivery import get_current_user, get_db
from app.config import settings
from app.models.food import FoodItem, FoodOrder, FoodOrderLine
from app.models.user import User


router = APIRouter(prefix="/api/food", tags=["RUVO Food"])

PHOTO_PREFIXES = {
    "data:image/jpeg;base64": b"\xff\xd8\xff",
    "data:image/png;base64": b"\x89PNG\r\n\x1a\n",
    "data:image/webp;base64": b"RIFF",
}
MAX_PHOTO_BYTES = 512 * 1024
PositiveId = Annotated[int, Field(strict=True, gt=0, le=2_147_483_647)]
RouteId = Annotated[int, Path(gt=0, le=2_147_483_647)]
Address = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=3, max_length=500)
]


class MenuItemInput(BaseModel):
    id: PositiveId | None = None
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=120)]
    price: int = Field(strict=True, ge=1, le=1_000_000)
    photo: str = Field(max_length=4 * ((MAX_PHOTO_BYTES + 2) // 3) + 32)
    available: bool
    pickup_address: Address

    @field_validator("photo")
    @classmethod
    def validate_photo(cls, value: str) -> str:
        prefix, _, encoded = value.partition(",")
        signature = PHOTO_PREFIXES.get(prefix)
        if signature is None:
            raise ValueError("Upload a JPEG, PNG or WebP image.")
        try:
            image = base64.b64decode(encoded, validate=True)
        except (binascii.Error, ValueError):
            raise ValueError("The image could not be read.") from None
        if len(image) > MAX_PHOTO_BYTES:
            raise ValueError("The image must be 512 KB or smaller.")
        if not image.startswith(signature) or (
            signature == b"RIFF" and image[8:12] != b"WEBP"
        ):
            raise ValueError("The image format does not match the selected file.")
        return value


class OrderLineInput(BaseModel):
    id: PositiveId
    quantity: int = Field(strict=True, ge=1, le=20)
    price: int | None = Field(default=None, strict=True, ge=1, le=1_000_000)


class OrderInput(BaseModel):
    items: list[OrderLineInput] = Field(min_length=1, max_length=20)
    address: Address
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    request_key: str | None = Field(default=None, pattern=r"^[A-Za-z0-9_-]{16,80}$")

    @model_validator(mode="after")
    def validate_items_and_location(self):
        if len({item.id for item in self.items}) != len(self.items):
            raise ValueError("Each dish can appear only once.")
        if (self.latitude is None) != (self.longitude is None):
            raise ValueError("Supply both coordinates for a map pin.")
        return self


class OrderStatusInput(BaseModel):
    status: Literal["accepted", "ready"]


class DriverStatusInput(BaseModel):
    status: Literal["picked_up", "delivered"]


def require_role(user: User, role: str) -> None:
    if user.role != role:
        raise HTTPException(403, "This action is unavailable for your account role.")


def pickup_group(item: FoodItem) -> str:
    normalized_address = " ".join(item.pickup_address.casefold().split())
    message = f"food-pickup\0{item.seller_id}\0{normalized_address}"
    return hmac.digest(settings.jwt_secret.encode(), message.encode(), "sha256").hex()


def menu_items(db: Session, seller_id: int | None = None) -> list[dict]:
    order_quantities = (
        select(
            FoodOrderLine.item_id,
            func.sum(FoodOrderLine.quantity).label("sold"),
        )
        .join(FoodOrder)
        .where(FoodOrder.status.in_(("ready", "picked_up", "delivered")))
        .group_by(FoodOrderLine.item_id)
        .subquery()
    )
    sold = func.coalesce(order_quantities.c.sold, 0)
    query = (
        select(FoodItem, User.full_name, sold)
        .join(User, FoodItem.seller_id == User.id)
        .outerjoin(order_quantities, FoodItem.id == order_quantities.c.item_id)
        .order_by(sold.desc(), FoodItem.id)
    )
    if seller_id is None:
        query = query.options(defer(FoodItem.photo)).where(
            FoodItem.available.is_(True),
            User.is_active.is_(True),
            User.is_phone_verified.is_(True),
            User.role == "seller",
        )
    else:
        query = query.where(FoodItem.seller_id == seller_id)

    return [
        {
            "id": item.id,
            "seller_id": item.seller_id,
            "seller_name": seller_name,
            "name": item.name,
            "price": item.price,
            "photo": item.photo if seller_id is not None else f"/api/food/menu/{item.id}/photo",
            "available": item.available,
            "sold": count,
            **(
                {"pickup_address": item.pickup_address}
                if seller_id is not None
                else {"pickup_group": pickup_group(item)}
            ),
        }
        for item, seller_name, count in db.execute(query.limit(50))
    ]


def order_response(order: FoodOrder, *, include_address: bool = True) -> dict:
    return {
        "id": order.id,
        "total": sum(line.quantity * line.price for line in order.lines),
        "status": order.status,
        **({"address": order.address} if include_address else {}),
        "items": [
            {"name": line.name, "price": line.price, "quantity": line.quantity}
            for line in order.lines
        ],
    }


@router.get("/menu")
def get_menu(db: Session = Depends(get_db)):
    return {"success": True, "items": menu_items(db)}


@router.get("/menu/{item_id}/photo")
def get_menu_photo(item_id: RouteId, db: Session = Depends(get_db)):
    photo = db.scalar(
        select(FoodItem.photo)
        .join(User, FoodItem.seller_id == User.id)
        .where(
            FoodItem.id == item_id,
            FoodItem.available.is_(True),
            User.is_active.is_(True),
            User.is_phone_verified.is_(True),
            User.role == "seller",
        )
    )
    if photo is None:
        raise HTTPException(404, "Menu item not found.")
    prefix, encoded = photo.split(",", 1)
    content_type = prefix.split(":", 1)[1].split(";", 1)[0]
    return Response(
        base64.b64decode(encoded),
        media_type=content_type,
        headers={"X-Content-Type-Options": "nosniff", "Cache-Control": "no-cache"},
    )


@router.get("/seller/menu")
def get_seller_menu(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "seller")
    return {"success": True, "items": menu_items(db, user.id)}


@router.post("/seller/menu")
def save_seller_item(
    data: MenuItemInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "seller")
    fields = data.model_dump(exclude={"id"})
    if data.id is None:
        # Serialize additions for one seller so the preview menu limit stays consistent.
        db.scalar(select(User.id).where(User.id == user.id).with_for_update())
        count = db.scalar(
            select(func.count(FoodItem.id)).where(FoodItem.seller_id == user.id)
        )
        if count >= 50:
            raise HTTPException(409, "A seller can have up to 50 menu items.")
        item = FoodItem(seller_id=user.id, **fields)
        db.add(item)
    else:
        item = db.scalar(
            select(FoodItem)
            .where(FoodItem.id == data.id, FoodItem.seller_id == user.id)
            .with_for_update()
        )
        if item is None:
            raise HTTPException(404, "Menu item not found.")
        item.name = data.name
        item.price = data.price
        item.photo = data.photo
        item.available = data.available
        item.pickup_address = data.pickup_address
    db.flush()
    item_id = item.id
    db.commit()
    return {"success": True, "id": item_id}


@router.post("/orders")
def create_food_order(
    data: OrderInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "customer")
    quantities = {line.id: line.quantity for line in data.items}
    quoted_prices = {line.id: line.price for line in data.items if line.price is not None}
    if data.request_key is not None:
        # Lock the customer before looking up the key so simultaneous retries agree.
        db.scalar(select(User.id).where(User.id == user.id).with_for_update())
        existing = db.scalar(
            select(FoodOrder)
            .options(selectinload(FoodOrder.lines))
            .where(FoodOrder.customer_id == user.id, FoodOrder.request_key == data.request_key)
        )
        if existing is not None:
            if (
                {line.item_id: line.quantity for line in existing.lines} != quantities
                or any(quoted_prices.get(line.item_id, line.price) != line.price for line in existing.lines)
                or (existing.address, existing.latitude, existing.longitude)
                != (data.address, data.latitude, data.longitude)
            ):
                raise HTTPException(409, "This order key was already used for a different order.")
            return {"success": True, "order": order_response(existing)}
    items = list(
        db.scalars(
            select(FoodItem)
            .join(User, FoodItem.seller_id == User.id)
            .where(
                FoodItem.id.in_(quantities),
                FoodItem.available.is_(True),
                User.is_active.is_(True),
                User.is_phone_verified.is_(True),
                User.role == "seller",
            )
            .order_by(FoodItem.id)
            .with_for_update(of=FoodItem)
        )
    )
    if len(items) != len(quantities):
        raise HTTPException(409, "A dish in your cart is no longer available.")
    if any(quoted_prices.get(item.id, item.price) != item.price for item in items):
        raise HTTPException(409, "A dish price changed. Refresh the menu before ordering.")
    seller_ids = {item.seller_id for item in items}
    if len(seller_ids) != 1:
        raise HTTPException(400, "Place a separate order for each seller.")
    if len({pickup_group(item) for item in items}) != 1:
        raise HTTPException(400, "Place a separate order for each pickup address.")

    order = FoodOrder(
        customer_id=user.id,
        seller_id=items[0].seller_id,
        address=data.address,
        pickup_address=items[0].pickup_address,
        latitude=data.latitude,
        longitude=data.longitude,
        request_key=data.request_key,
        lines=[
            FoodOrderLine(
                item_id=item.id,
                name=item.name,
                price=item.price,
                quantity=quantities[item.id],
            )
            for item in items
        ],
    )
    db.add(order)
    db.flush()
    result = order_response(order)
    db.commit()
    return {"success": True, "order": result}


@router.get("/orders")
def get_food_orders(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    if user.role == "customer":
        belongs_to_user = FoodOrder.customer_id == user.id
    elif user.role == "seller":
        belongs_to_user = FoodOrder.seller_id == user.id
    else:
        raise HTTPException(403, "This action is unavailable for your account role.")
    orders = db.scalars(
        select(FoodOrder)
        .options(selectinload(FoodOrder.lines))
        .where(belongs_to_user)
        .order_by(FoodOrder.created_at.desc(), FoodOrder.id.desc())
        .limit(100)
    )
    return {
        "success": True,
        "orders": [
            order_response(order, include_address=user.role == "customer")
            for order in orders
        ],
    }


@router.post("/orders/{order_id}/status")
def update_order_status(
    order_id: RouteId,
    data: OrderStatusInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "seller")
    order = db.scalar(
        select(FoodOrder)
        .where(FoodOrder.id == order_id, FoodOrder.seller_id == user.id)
        .with_for_update()
    )
    if order is None:
        raise HTTPException(404, "Order not found.")
    previous_status = {"accepted": "pending", "ready": "accepted"}[data.status]
    if order.status not in (previous_status, data.status):
        raise HTTPException(409, "This order has moved past that action.")
    order.status = data.status
    db.commit()
    return {"success": True, "status": data.status}


@router.get("/driver/orders")
def get_driver_orders(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "driver")
    orders = db.execute(
        select(FoodOrder, User.full_name)
        .join(User, User.id == FoodOrder.seller_id)
        .options(selectinload(FoodOrder.lines))
        .where(
            or_(
                and_(FoodOrder.status == "ready", FoodOrder.driver_id.is_(None)),
                and_(
                    FoodOrder.status == "picked_up", FoodOrder.driver_id == user.id
                ),
            ),
        )
        .order_by(FoodOrder.driver_id.is_not(None).desc(), FoodOrder.created_at)
        .limit(100)
    )
    result = []
    for order, seller_name in orders:
        record = order_response(order, include_address=order.driver_id == user.id)
        record["seller_name"] = seller_name
        record["pickup_address"] = order.pickup_address
        if order.driver_id == user.id:
            record["latitude"] = order.latitude
            record["longitude"] = order.longitude
        result.append(record)
    return {"success": True, "orders": result}


@router.post("/driver/orders/{order_id}/status")
def update_driver_order_status(
    order_id: RouteId,
    data: DriverStatusInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    order = db.scalar(
        select(FoodOrder)
        .where(
            FoodOrder.id == order_id,
            or_(FoodOrder.driver_id.is_(None), FoodOrder.driver_id == user.id),
        )
        .with_for_update()
    )
    if order is None:
        raise HTTPException(404, "Order not found.")
    if data.status == "picked_up" and order.status == "ready" and order.driver_id is None:
        order.driver_id = user.id
    elif order.driver_id != user.id or order.status not in ("picked_up", data.status):
        raise HTTPException(409, "The order is unavailable for that action.")
    order.status = data.status
    db.commit()
    return {"success": True, "status": data.status}
