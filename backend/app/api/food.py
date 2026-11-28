import base64
import binascii
import hmac
import re
from datetime import datetime, timedelta, timezone
from typing import Annotated, Literal
from urllib.parse import urlsplit

from fastapi import APIRouter, Depends, HTTPException, Path, Response
from fastapi.responses import RedirectResponse
from pydantic import BaseModel, Field, StringConstraints, field_validator, model_validator
from sqlalchemy import and_, case, delete, func, or_, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Session, aliased, defer, selectinload

from app.api.delivery import get_current_user, get_db
from app.config import settings
from app.models.food import DriverCatalogGrant, FoodItem, FoodOrder, FoodOrderLine, FoodOrderLocation
from app.models.user import User


router = APIRouter(prefix="/api/food", tags=["RUVO Food"])

PHOTO_PREFIXES = {
    "data:image/jpeg;base64": b"\xff\xd8\xff",
    "data:image/png;base64": b"\x89PNG\r\n\x1a\n",
    "data:image/webp;base64": b"RIFF",
}
MAX_PHOTO_BYTES = 5 * 1024 * 1024
MAX_SELLER_MENU_ITEMS = 100
MAX_PUBLIC_MENU_ITEMS = 200
PREVIEW_DINNER_SELLER = "RUVO Dinner Kitchen"
LOCATION_FRESHNESS = timedelta(seconds=45)
PREVIEW_PHOTO_HOSTS = {
    "exploresrilanka.lk",
    "upload.wikimedia.org",
    "images.happycow.net",
    "www.dailylife.lk",
    "www.chinesedragoncafe.com",
    "farm7.static.flickr.com",
    "ordernow.lk",
    "www.pastimahiyangana.lk",
    "tb-static.uber.com",
    "static.showit.co",
    "d2ncjxd2rk2vpl.cloudfront.net",
    "api.bigplate.lk",
        "bmkltsly13vb.compat.objectstorage.ap-singapore-1.oraclecloud.com",
    "b70f084e29f3f8faffb0-389fffc5b90936635d166a32fdb11b6a.ssl.cf3.rackcdn.com",
    "srilankanrolls.com",
    "d1w7312wesee68.cloudfront.net",
        "d1wvfb9o4f1cvo.cloudfront.net",
    "media.timeout.com",
    "www.islandsmile.org",
    "cdn.myportfolio.com",
    "www.mylankanfoodjournal.com",
    "stat.ameba.jp",
    "storage.googleapis.com",
    "topsrilankanrecipe.com",
    "2.bp.blogspot.com",
    "www.unileverfoodsolutions.lk",
}
PositiveId = Annotated[int, Field(strict=True, gt=0, le=2_147_483_647)]
UserId = Annotated[int, Field(strict=True, gt=0, le=9_223_372_036_854_775_807)]
RouteId = Annotated[int, Path(gt=0, le=2_147_483_647)]
Address = Annotated[
    str, StringConstraints(strip_whitespace=True, min_length=3, max_length=500)
]


class MenuItemInput(BaseModel):
    id: PositiveId | None = None
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=120)]
    price: int = Field(strict=True, ge=1, le=1_000_000)
    photo: str | None = Field(default=None, max_length=4 * ((MAX_PHOTO_BYTES + 2) // 3) + 32)
    available: bool
    pickup_address: Address

    @field_validator("photo")
    @classmethod
    def validate_photo(cls, value: str | None) -> str | None:
        if value is None:
            return None
        prefix, _, encoded = value.partition(",")
        signature = PHOTO_PREFIXES.get(prefix)
        if signature is None:
            raise ValueError("Upload a JPEG, PNG or WebP image.")
        try:
            image = base64.b64decode(encoded, validate=True)
        except (binascii.Error, ValueError):
            raise ValueError("The image could not be read.") from None
        if len(image) > MAX_PHOTO_BYTES:
            raise ValueError("The image must be 5 MB or smaller.")
        if not image.startswith(signature) or (
            signature == b"RIFF" and image[8:12] != b"WEBP"
        ):
            raise ValueError("The image format does not match the selected file.")
        return value


class OrderLineInput(BaseModel):
    id: PositiveId
    quantity: int = Field(strict=True, ge=1, le=20)
    price: int | None = Field(default=None, strict=True, ge=1, le=1_000_000)


class DriverMenuItemInput(MenuItemInput):
    seller_id: UserId | None = None


class MenuAvailabilityInput(BaseModel):
    available: bool = Field(strict=True)


class DriverAccessInput(BaseModel):
    phone: str | None = Field(default=None, max_length=24)
    driver_id: UserId | None = None
    enabled: bool = Field(strict=True)

    @field_validator("phone")
    @classmethod
    def normalize_phone(cls, phone: str | None) -> str | None:
        if phone is None:
            return None
        phone = phone.strip().replace(" ", "").replace("-", "")
        if phone.startswith("+94"):
            phone = phone[1:]
        elif phone.startswith("0"):
            phone = "94" + phone[1:]
        if not re.fullmatch(r"947[0-9]{8}", phone):
            raise ValueError("Enter a valid Sri Lankan mobile number.")
        return phone

    @model_validator(mode="after")
    def validate_driver_identifier(self):
        if self.enabled and self.phone is None:
            raise ValueError("Enter the rider's verified phone number.")
        if (self.phone is None) == (self.driver_id is None):
            raise ValueError("Choose one rider.")
        return self


class DriverLocationInput(BaseModel):
    enabled: bool = Field(strict=True)
    latitude: float | None = Field(default=None, ge=-90, le=90, allow_inf_nan=False)
    longitude: float | None = Field(default=None, ge=-180, le=180, allow_inf_nan=False)

    @model_validator(mode="after")
    def validate_coordinates(self):
        if self.enabled and (self.latitude is None or self.longitude is None):
            raise ValueError("Share both coordinates when tracking is on.")
        if not self.enabled and (self.latitude is not None or self.longitude is not None):
            raise ValueError("Omit coordinates when tracking is off.")
        return self


class OrderInput(BaseModel):
    driver_id: Annotated[int, Field(strict=True, gt=0, le=9223372036854775807)] | None = None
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
    status: Literal["accepted", "ready", "picked_up", "delivered", "start_delivery"]


def require_role(user: User, role: str) -> None:
    if user.role != role:
        raise HTTPException(403, "This action is unavailable for your account role.")


def pickup_group(item: FoodItem) -> str:
    normalized_address = " ".join(item.pickup_address.casefold().split())
    message = f"food-pickup\0{item.seller_id}\0{normalized_address}"
    return hmac.digest(settings.jwt_secret.encode(), message.encode(), "sha256").hex()


def preview_dinner(seller_name: str, name: str) -> dict:
    if settings.app_env != "development" or seller_name != PREVIEW_DINNER_SELLER:
        return {}
    parts = name.split(" · ")
    if len(parts) != 3 or any(not part.strip() for part in parts):
        return {}
    category, dish, portion = parts
    return {
        "preview_dinner": True,
        "category": category,
        "dish": dish,
        "portion": portion,
    }


def trusted_preview_photo(photo: str) -> bool:
    if any(ord(character) < 32 or ord(character) == 127 for character in photo):
        return False
    try:
        url = urlsplit(photo)
        return (
            url.scheme == "https"
            and url.hostname in PREVIEW_PHOTO_HOSTS
            and url.username is None
            and url.password is None
            and url.port in (None, 443)
        )
    except ValueError:
        return False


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
        select(FoodItem, User.full_name, sold, FoodItem.photo != "")
        .join(User, FoodItem.seller_id == User.id)
        .outerjoin(order_quantities, FoodItem.id == order_quantities.c.item_id)
        .order_by(sold.desc(), FoodItem.id)
    )
    if seller_id is None:
        query = query.options(defer(FoodItem.photo)).where(
            User.is_active.is_(True),
            User.is_phone_verified.is_(True),
            User.role == "seller",
        )
    else:
        query = query.where(FoodItem.seller_id == seller_id)

    limit = MAX_PUBLIC_MENU_ITEMS if seller_id is None else MAX_SELLER_MENU_ITEMS
    items = []
    for item, seller_name, count, has_photo in db.execute(query.limit(limit)):
        preview = preview_dinner(seller_name, item.name)
        photo_path = f"/api/food/menu/{item.id}/photo" if has_photo else ""
        if seller_id is not None and not preview:
            photo_path = item.photo if item.photo.partition(",")[0] in PHOTO_PREFIXES else ""
        items.append({
            "id": item.id,
            "seller_id": item.seller_id,
            "seller_name": seller_name,
            "name": item.name,
            "price": item.price,
            "photo": photo_path,
            "available": item.available,
            "sold": count,
            **(
                {"pickup_address": item.pickup_address}
                if seller_id is not None
                else {"pickup_group": pickup_group(item)}
            ),
            **preview,
        })
    return items


def order_response(order: FoodOrder, *, include_address: bool = True) -> dict:
    return {
        "id": order.id,
        "total": sum(line.quantity * line.price for line in order.lines),
        "status": order.status,
        **({"address": order.address} if include_address else {}),
        "items": [
            {"id": line.item_id, "name": line.name, "price": line.price, "quantity": line.quantity}
            for line in order.lines
        ],
    }


@router.get("/menu")
def get_menu(db: Session = Depends(get_db)):
    drivers = db.execute(
        select(User.id, User.full_name, DriverCatalogGrant.seller_id)
        .outerjoin(DriverCatalogGrant, DriverCatalogGrant.driver_id == User.id)
        .where(User.role == "driver", User.is_active.is_(True), User.is_phone_verified.is_(True))
        .order_by(User.full_name, User.id)
    )
    directory = {}
    for driver_id, name, seller_id in drivers:
        driver = directory.setdefault(driver_id, {"id": driver_id, "name": name, "seller_ids": []})
        if seller_id is not None:
            driver["seller_ids"].append(seller_id)
    return {"success": True, "items": menu_items(db), "drivers": list(directory.values())}


@router.get("/menu/{item_id}/photo")
def get_menu_photo(item_id: RouteId, db: Session = Depends(get_db)):
    result = db.execute(
        select(FoodItem.photo, User.full_name, FoodItem.name)
        .join(User, FoodItem.seller_id == User.id)
        .where(
            FoodItem.id == item_id,
            User.is_active.is_(True),
            User.is_phone_verified.is_(True),
            User.role == "seller",
        )
    ).one_or_none()
    if result is None:
        raise HTTPException(404, "Menu item not found.")
    photo, seller_name, name = result
    if preview_dinner(seller_name, name) and trusted_preview_photo(photo):
        return RedirectResponse(photo, headers={"Cache-Control": "no-store"})
    prefix, _, encoded = photo.partition(",")
    if prefix not in PHOTO_PREFIXES:
        raise HTTPException(404, "Menu photo not found.")
    try:
        content = base64.b64decode(encoded, validate=True)
    except (binascii.Error, ValueError):
        raise HTTPException(404, "Menu photo not found.") from None
    content_type = prefix.split(":", 1)[1].split(";", 1)[0]
    return Response(
        content,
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
    return save_menu_item(db, data, user.id)


def save_menu_item(
    db: Session, data: MenuItemInput, seller_id: int, *, allow_missing_photo: bool = False
) -> dict:
    fields = data.model_dump(exclude={"id", "seller_id"})
    if data.id is None:
        if data.photo is None and not allow_missing_photo:
            raise HTTPException(422, "Upload a menu photo.")
        fields["photo"] = data.photo or ""
        # Serialize additions for one seller so the preview menu limit stays consistent.
        db.scalar(select(User.id).where(User.id == seller_id).with_for_update())
        count = db.scalar(
            select(func.count(FoodItem.id)).where(FoodItem.seller_id == seller_id)
        )
        if count >= MAX_SELLER_MENU_ITEMS:
            raise HTTPException(409, f"A seller can have up to {MAX_SELLER_MENU_ITEMS} menu items.")
        item = FoodItem(seller_id=seller_id, **fields)
        db.add(item)
    else:
        item = db.scalar(
            select(FoodItem)
            .where(FoodItem.id == data.id, FoodItem.seller_id == seller_id)
            .with_for_update()
        )
        if item is None:
            raise HTTPException(404, "Menu item not found.")
        item.name = data.name
        item.price = data.price
        if data.photo is not None:
            item.photo = data.photo
        item.available = data.available
        item.pickup_address = data.pickup_address
    db.flush()
    item_id = item.id
    db.commit()
    return {"success": True, "id": item_id}


@router.get("/seller/driver-access")
def get_seller_driver_access(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "seller")
    drivers = db.execute(
        select(User.id, User.full_name, User.phone)
        .join(DriverCatalogGrant, DriverCatalogGrant.driver_id == User.id)
        .where(DriverCatalogGrant.seller_id == user.id)
        .order_by(User.full_name, User.id)
    )
    return {
        "success": True,
        "drivers": [
            {"id": driver_id, "name": name, "phone_suffix": phone[-4:]}
            for driver_id, name, phone in drivers
        ],
    }


@router.post("/seller/driver-access")
def set_seller_driver_access(
    data: DriverAccessInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "seller")
    driver_id = data.driver_id
    if data.phone is not None:
        driver = db.scalar(
            select(User).where(User.phone == data.phone, User.role == "driver").with_for_update()
        )
        if data.enabled and (
            driver is None or not driver.is_active or not driver.is_phone_verified
        ):
            raise HTTPException(404, "No active verified rider found for that number.")
        driver_id = driver.id if driver is not None else None
    if driver_id is not None:
        if data.enabled:
            db.execute(
                insert(DriverCatalogGrant)
                .values(driver_id=driver_id, seller_id=user.id)
                .on_conflict_do_nothing()
            )
        else:
            db.execute(
                delete(DriverCatalogGrant).where(
                    DriverCatalogGrant.driver_id == driver_id,
                    DriverCatalogGrant.seller_id == user.id,
                )
            )
        db.commit()
    return {"success": True, "enabled": data.enabled}


def driver_catalog_sellers(db: Session, driver_id: int, *, lock: bool = False):
    query = (
        select(User.id, User.full_name)
        .join(DriverCatalogGrant, DriverCatalogGrant.seller_id == User.id)
        .where(
            DriverCatalogGrant.driver_id == driver_id,
            User.role == "seller",
            User.is_active.is_(True),
            User.is_phone_verified.is_(True),
        )
        .order_by(User.id)
    )
    if lock:
        query = query.with_for_update(read=True, of=DriverCatalogGrant)
    return dict(db.execute(query).all())


@router.get("/driver/menu")
def get_driver_menu(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id)
    return {
        "success": True,
        "sellers": [{"id": seller_id, "name": name} for seller_id, name in sellers.items()],
        "items": [
            item
            for seller_id in sellers
            for item in menu_items(db, seller_id)
        ],
    }


@router.post("/driver/menu")
def save_driver_menu_item(
    data: DriverMenuItemInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id, lock=True)
    if not sellers:
        raise HTTPException(403, "You have no assigned seller catalogs.")
    seller_id = data.seller_id
    if data.id is not None:
        seller_id = db.scalar(
            select(FoodItem.seller_id)
            .where(FoodItem.id == data.id, FoodItem.seller_id.in_(sellers))
        )
        if seller_id is None:
            raise HTTPException(404, "Menu item not found.")
        if data.seller_id is not None and data.seller_id != seller_id:
            raise HTTPException(400, "That item belongs to a different catalog.")
    elif seller_id is None:
        if len(sellers) != 1:
            raise HTTPException(400, "Choose a seller catalog.")
        seller_id = next(iter(sellers))
    if seller_id not in sellers:
        raise HTTPException(403, "That seller catalog is not assigned to you.")
    return save_menu_item(db, data, seller_id, allow_missing_photo=True)


@router.post("/driver/menu/{item_id}/availability")
def update_driver_menu_availability(
    item_id: RouteId,
    data: MenuAvailabilityInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id, lock=True)
    item = db.scalar(
        select(FoodItem)
        .where(FoodItem.id == item_id, FoodItem.seller_id.in_(sellers))
        .with_for_update()
    )
    if item is None:
        raise HTTPException(404, "Menu item not found.")
    item.available = data.available
    db.commit()
    return {"success": True, "id": item_id, "available": data.available}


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
                (data.driver_id is not None and existing.driver_id != data.driver_id)
                or {line.item_id: line.quantity for line in existing.lines} != quantities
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

    if data.driver_id is not None:
        driver = db.scalar(
            select(User.id)
            .join(DriverCatalogGrant, DriverCatalogGrant.driver_id == User.id)
            .where(
                User.id == data.driver_id,
                User.role == "driver",
                User.is_active.is_(True),
                User.is_phone_verified.is_(True),
                DriverCatalogGrant.seller_id == items[0].seller_id,
            )
            .with_for_update(read=True, of=DriverCatalogGrant)
        )
        if driver is None:
            raise HTTPException(409, "The selected rider is unavailable for this kitchen.")

    order = FoodOrder(
        customer_id=user.id,
        driver_id=data.driver_id,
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
        driver = aliased(User)
        rows = db.execute(
            select(FoodOrder, driver.full_name, driver.phone)
            .outerjoin(driver, driver.id == FoodOrder.driver_id)
            .options(selectinload(FoodOrder.lines))
            .where(FoodOrder.customer_id == user.id)
            .order_by(FoodOrder.created_at.desc(), FoodOrder.id.desc())
            .limit(100)
        )
        return {
            "success": True,
            "orders": [
                {
                    **order_response(order, include_address=True),
                    "latitude": order.latitude,
                    "longitude": order.longitude,
                    **(
                        {
                            "driver_name": driver_name,
                            "driver_phone": driver_phone,
                        }
                        if driver_phone
                        and order.status in ("accepted", "ready", "picked_up")
                        else {}
                    ),
                }
                for order, driver_name, driver_phone in rows
            ],
        }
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
            order_response(order, include_address=False)
            for order in orders
        ],
    }


class PendingOrderChange(BaseModel):
    quantities: dict[int, Annotated[int, Field(strict=True, ge=0, le=20)]] | None = Field(
        default=None, min_length=1, max_length=20
    )
    cancel: bool = False


@router.post("/orders/{order_id}/change")
def change_pending_order(
    order_id: RouteId,
    data: PendingOrderChange,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "customer")
    order = db.scalar(
        select(FoodOrder)
        .where(FoodOrder.id == order_id, FoodOrder.customer_id == user.id)
        .with_for_update()
    )
    if order is None:
        raise HTTPException(404, "Order not found.")
    if data.cancel and order.status == "cancelled":
        return {"success": True, "order": order_response(order)}
    if order.status != "pending":
        raise HTTPException(409, "The kitchen already accepted this order.")
    if data.cancel and data.quantities is None:
        order.status = "cancelled"
    elif not data.cancel and data.quantities is not None:
        quantities = data.quantities
        original_ids = {line.item_id for line in order.lines}
        if not quantities.keys() <= original_ids or not any(quantities.values()):
            raise HTTPException(400, "Keep at least one item already in this order.")
        increases = [
            line.item_id for line in order.lines
            if quantities.get(line.item_id, 0) > line.quantity
        ]
        if increases:
            items = db.scalars(
                select(FoodItem).where(FoodItem.id.in_(increases)).with_for_update()
            ).all()
            if len(items) != len(increases) or any(not item.available for item in items):
                raise HTTPException(409, "An item you increased is sold out.")
        for line in list(order.lines):
            quantity = quantities.get(line.item_id, 0)
            if quantity:
                line.quantity = quantity
            else:
                order.lines.remove(line)
    else:
        raise HTTPException(400, "Choose either edit or cancel.")
    result = order_response(order)
    db.commit()
    return {"success": True, "order": result}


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
    assigned_kitchens = select(DriverCatalogGrant.seller_id).where(
        DriverCatalogGrant.driver_id == user.id
    )
    customer = aliased(User)
    orders = db.execute(
        select(FoodOrder, User.full_name, customer.full_name, customer.phone)
        .join(User, User.id == FoodOrder.seller_id)
        .join(customer, customer.id == FoodOrder.customer_id)
        .options(selectinload(FoodOrder.lines))
        .where(
            or_(
                and_(
                    FoodOrder.status.in_(("pending", "accepted")),
                    FoodOrder.seller_id.in_(assigned_kitchens),
                    FoodOrder.driver_id.is_(None),
                ),
                and_(FoodOrder.status == "ready", FoodOrder.driver_id.is_(None)),
                and_(
                    FoodOrder.status.in_(("pending", "accepted", "ready", "picked_up")),
                    FoodOrder.driver_id == user.id,
                ),
            ),
        )
        .order_by(
            case((FoodOrder.status == "pending", 0), (FoodOrder.driver_id.is_(None), 1), else_=2),
            FoodOrder.created_at.desc(),
            FoodOrder.id.desc(),
        )
        .limit(100)
    )
    result = []
    for order, seller_name, customer_name, customer_phone in orders:
        can_see_pin = order.driver_id == user.id and order.status == "picked_up"
        record = order_response(order, include_address=can_see_pin)
        record["seller_name"] = seller_name
        if order.driver_id == user.id:
            record["customer_name"] = customer_name
            if order.status in ("accepted", "ready", "picked_up") and customer_phone:
                record["customer_phone"] = customer_phone
        record["pickup_address"] = order.pickup_address
        if can_see_pin:
            record["latitude"] = order.latitude
            record["longitude"] = order.longitude
        result.append(record)
    return {"success": True, "orders": result}


@router.get("/driver/history")
def get_driver_history(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "driver")
    customer = aliased(User)
    orders = db.execute(
        select(FoodOrder, User.full_name, customer.full_name)
        .join(User, User.id == FoodOrder.seller_id)
        .join(customer, customer.id == FoodOrder.customer_id)
        .options(selectinload(FoodOrder.lines))
        .where(FoodOrder.driver_id == user.id, FoodOrder.status == "delivered")
        .order_by(FoodOrder.created_at.desc())
        .limit(100)
    )
    return {
        "success": True,
        "orders": [
            {**order_response(order), "seller_name": seller_name, "customer_name": customer_name}
            for order, seller_name, customer_name in orders
        ],
    }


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
    if data.status == "start_delivery":
        if order.driver_id == user.id and order.status == "picked_up":
            return {"success": True, "status": order.status}
        if order.status not in ("pending", "accepted", "ready"):
            raise HTTPException(409, "The order is unavailable for that action.")
        grant = db.scalar(
            select(DriverCatalogGrant)
            .where(DriverCatalogGrant.driver_id == user.id, DriverCatalogGrant.seller_id == order.seller_id)
            .with_for_update()
        )
        if grant is None and (order.status != "ready" or order.driver_id is not None):
            raise HTTPException(403, "This kitchen is not assigned to you.")
        order.driver_id = user.id
        order.status = "picked_up"
        db.commit()
        return {"success": True, "status": order.status}
    if data.status in ("accepted", "ready"):
        grant = db.scalar(
            select(DriverCatalogGrant)
            .where(
                DriverCatalogGrant.driver_id == user.id,
                DriverCatalogGrant.seller_id == order.seller_id,
            )
            .with_for_update()
        )
        if grant is None:
            raise HTTPException(403, "This kitchen is not assigned to you.")
        required = {"accepted": "pending", "ready": "accepted"}[data.status]
        if order.driver_id is not None or order.status not in (required, data.status):
            raise HTTPException(409, "The order is unavailable for that action.")
    elif data.status == "picked_up" and order.status == "ready" and order.driver_id is None:
        order.driver_id = user.id
    elif order.driver_id != user.id or order.status not in ("picked_up", data.status):
        raise HTTPException(409, "The order is unavailable for that action.")
    order.status = data.status
    if data.status == "delivered":
        location = db.get(FoodOrderLocation, order.id)
        if location is not None:
            db.delete(location)
    db.commit()
    return {"success": True, "status": data.status}


@router.post("/driver/orders/{order_id}/location")
def set_order_location(
    order_id: RouteId,
    data: DriverLocationInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    order = db.scalar(
        select(FoodOrder)
        .where(FoodOrder.id == order_id, FoodOrder.driver_id == user.id)
        .with_for_update()
    )
    if order is None or order.status not in ("picked_up", "delivered"):
        raise HTTPException(404, "Active order not found.")
    if data.enabled and order.status != "picked_up":
        raise HTTPException(404, "Active order not found.")

    location = db.get(FoodOrderLocation, order.id)
    if not data.enabled:
        if location is not None:
            db.delete(location)
    else:
        if location is None:
            location = FoodOrderLocation(order_id=order.id)
            db.add(location)
        location.latitude = data.latitude
        location.longitude = data.longitude
        location.updated_at = datetime.now(timezone.utc)
    db.commit()
    return {"success": True, "enabled": data.enabled}


@router.post("/driver/location")
def share_driver_location(
    data: DriverLocationInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    order_ids = db.scalars(
        select(FoodOrder.id)
        .where(FoodOrder.driver_id == user.id, FoodOrder.status == "picked_up")
        .order_by(FoodOrder.id)
        .with_for_update()
    ).all()
    if order_ids and data.enabled:
        now = datetime.now(timezone.utc)
        statement = insert(FoodOrderLocation).values([
            {"order_id": order_id, "latitude": data.latitude, "longitude": data.longitude, "updated_at": now}
            for order_id in order_ids
        ])
        db.execute(statement.on_conflict_do_update(
            index_elements=[FoodOrderLocation.order_id],
            set_={"latitude": statement.excluded.latitude, "longitude": statement.excluded.longitude,
                  "updated_at": statement.excluded.updated_at},
        ))
    elif order_ids:
        db.execute(delete(FoodOrderLocation).where(FoodOrderLocation.order_id.in_(order_ids)))
    db.commit()
    return {"success": True, "enabled": data.enabled, "active_orders": len(order_ids)}


@router.get("/orders/{order_id}/location")
def get_order_location(
    order_id: RouteId,
    response: Response,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "customer")
    order = db.get(FoodOrder, order_id)
    if order is None or order.customer_id != user.id or order.status != "picked_up":
        raise HTTPException(404, "Active order not found.")
    location = db.scalar(
        select(FoodOrderLocation)
        .join(User, User.id == order.driver_id)
        .where(
            FoodOrderLocation.order_id == order_id,
            User.role == "driver",
            User.is_phone_verified.is_(True),
            User.is_active.is_(True),
        )
    )
    response.headers["Cache-Control"] = "private, no-store"
    if location is None:
        return {"success": True, "enabled": False}
    if location.updated_at <= datetime.now(timezone.utc) - LOCATION_FRESHNESS:
        return {"success": True, "enabled": False, "stale": True}
    return {
        "success": True,
        "enabled": True,
        "latitude": location.latitude,
        "longitude": location.longitude,
        "updated_at": location.updated_at.isoformat(),
    }
