import asyncio
import base64
import binascii
import hmac
import re
import time
from datetime import datetime, timedelta, timezone
from typing import Annotated, Literal
from urllib.parse import urljoin, urlsplit

from fastapi import APIRouter, Depends, HTTPException, Path, Query, Response
from fastapi.responses import RedirectResponse
from pydantic import BaseModel, Field, StringConstraints, field_validator, model_validator
from sqlalchemy import and_, case, delete, func, or_, select
from sqlalchemy.dialects.postgresql import insert
from sqlalchemy.orm import Session, aliased, defer, selectinload

from app.api.availability import resolve_effective_cutoff
from app.api.delivery import get_current_user, get_db
from app.config import settings
from app.models.driver_availability import DriverAvailability
from app.models.food import DriverCatalogGrant, FoodItem, FoodOrder, FoodOrderLine, FoodOrderLocation
from app.models.food_deleted import DeletedFoodItem, HiddenFoodOrder
from app.models.food_extras import FoodOrderAlert, FoodOrderExtra
from app.models.user import User
from app.services.menu_importer import (
    infer_category,
    is_unreliable_photo_url,
    match_dish_photo,
    normalize_category_name,
    parse_menu_text,
)


router = APIRouter(prefix="/api/food", tags=["RUVO Food"])

PHOTO_PREFIXES = {
    "data:image/jpeg;base64": b"\xff\xd8\xff",
    "data:image/png;base64": b"\x89PNG\r\n\x1a\n",
    "data:image/webp;base64": b"RIFF",
}
MAX_PHOTO_BYTES = 5 * 1024 * 1024
MAX_PROXY_PHOTO_BYTES = 2 * 1024 * 1024
ALLOWED_PROXY_IMAGE_TYPES = frozenset({
    "image/jpeg",
    "image/png",
    "image/webp",
    "image/gif",
    "image/avif",
})
_PHOTO_PROXY_SEM: asyncio.Semaphore | None = None
_PHOTO_PROXY_CLIENT = None


def _get_photo_proxy_sem() -> asyncio.Semaphore:
    global _PHOTO_PROXY_SEM
    if _PHOTO_PROXY_SEM is None:
        _PHOTO_PROXY_SEM = asyncio.Semaphore(6)
    return _PHOTO_PROXY_SEM


def _get_photo_proxy_client():
    global _PHOTO_PROXY_CLIENT
    if _PHOTO_PROXY_CLIENT is None or _PHOTO_PROXY_CLIENT.is_closed:
        import httpx  # noqa: PLC0415

        _PHOTO_PROXY_CLIENT = httpx.AsyncClient(
            timeout=httpx.Timeout(connect=5.0, read=6.0, write=5.0, pool=5.0),
            follow_redirects=False,
            limits=httpx.Limits(max_connections=10, max_keepalive_connections=4),
        )
    return _PHOTO_PROXY_CLIENT
MAX_SELLER_MENU_ITEMS = 250
STANDARD_DELIVERY_FEE = 250


def _customer_delivery_fee(driver_id: int | None) -> int:
    if driver_id is not None and driver_id == settings.whatsapp_pilot_driver_id:
        return 0
    return STANDARD_DELIVERY_FEE
MAX_PUBLIC_MENU_ITEMS = 2000
PREVIEW_DINNER_SELLER = "RUVO Dinner Kitchen"
LOCATION_FRESHNESS = timedelta(seconds=45)
PREVIEW_PHOTO_HOSTS = {
    "exploresrilanka.lk",
    "upload.wikimedia.org",
    "pixabay.com",
    "cdn.pixabay.com",
    "images.pexels.com",
    "images.unsplash.com",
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
    original_price: int | None = Field(default=None, strict=True, ge=1, le=1_000_000)
    offer_label: str | None = Field(default=None, max_length=40)
    offer_starts_at: datetime | None = None
    offer_expires_at: datetime | None = None
    offer_duration_minutes: int | None = Field(default=None, strict=True, ge=15, le=43200)
    photo: str | None = Field(default=None, max_length=4 * ((MAX_PHOTO_BYTES + 2) // 3) + 32)
    available: bool
    pickup_address: Address

    @field_validator("photo")
    @classmethod
    def validate_photo(cls, value: str | None) -> str | None:
        if value is None or value == "":
            return value
        if is_self_hosted_dish_photo(value):
            return value
        if value.startswith("https://") and trusted_preview_photo(value):
            return value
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
    quoted_delivery_fee: int | None = Field(default=None, strict=True, ge=0)
    driver_id: Annotated[int, Field(strict=True, gt=0, le=9223372036854775807)] | None = None
    items: list[OrderLineInput] = Field(min_length=1, max_length=20)
    address: Address
    latitude: float | None = Field(default=None, ge=-90, le=90, allow_inf_nan=False)
    longitude: float | None = Field(default=None, ge=-180, le=180, allow_inf_nan=False)
    request_key: str | None = Field(default=None, pattern=r"^[A-Za-z0-9_-]{16,80}$")
    note: str | None = Field(default=None, max_length=300)

    @field_validator("note")
    @classmethod
    def clean_note(cls, value: str | None) -> str | None:
        if value is None:
            return None
        cleaned = value.strip()
        return cleaned if cleaned else None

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
    parts = name.split(" \u00b7 ")
    if len(parts) != 3 or any(not part.strip() for part in parts):
        return {}
    category, dish, portion = parts
    return {
        "preview_dinner": True,
        "category": normalize_category_name(category),
        "dish": dish.strip(),
        "portion": portion.strip(),
    }


def is_self_hosted_dish_photo(photo: str) -> bool:
    if not photo or not photo.startswith("/static/dishes/"):
        return False
    name = photo[len("/static/dishes/"):]
    return bool(re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,60}\.(?:jpg|jpeg|png|webp)", name))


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


@router.get("/photo")
async def proxy_food_photo(url: str = Query(..., min_length=12, max_length=2048)):
    """Same-origin CORS-safe, streaming, XSS-safe image proxy for whitelisted dish hosts."""
    target = url.strip()
    if not trusted_preview_photo(target):
        raise HTTPException(status_code=400, detail="Untrusted photo URL")

    headers = {
        "User-Agent": f"RUVO-PhotoProxy/1.0 (+{settings.public_base_url})",
        "Accept": "image/avif,image/webp,image/png,image/jpeg,image/gif,*/*;q=0.5",
    }
    sem = _get_photo_proxy_sem()
    async with sem:
        client = _get_photo_proxy_client()
        current = target
        try:
            for _ in range(3):
                async with client.stream("GET", current, headers=headers) as resp:
                    if resp.status_code in (301, 302, 303, 307, 308):
                        raw_loc = (resp.headers.get("location") or "").strip()
                        loc = urljoin(current, raw_loc) if raw_loc else ""
                        if not loc or not trusted_preview_photo(loc):
                            raise HTTPException(status_code=400, detail="Untrusted photo redirect")
                        current = loc
                        continue
                    if resp.status_code != 200:
                        raise HTTPException(status_code=502, detail="Photo unavailable")

                    content_type = (resp.headers.get("content-type") or "").split(";", 1)[0].strip().lower()
                    if content_type not in ALLOWED_PROXY_IMAGE_TYPES:
                        raise HTTPException(status_code=415, detail="URL did not return a supported raster image")

                    declared_len = resp.headers.get("content-length")
                    if declared_len and declared_len.isdigit() and int(declared_len) > MAX_PROXY_PHOTO_BYTES:
                        raise HTTPException(status_code=413, detail="Photo exceeds size limit")

                    chunks = bytearray()
                    async for chunk in resp.aiter_bytes(chunk_size=32768):
                        chunks.extend(chunk)
                        if len(chunks) > MAX_PROXY_PHOTO_BYTES:
                            raise HTTPException(status_code=413, detail="Photo exceeds size limit")

                    if not chunks:
                        raise HTTPException(status_code=502, detail="Empty photo response")

                    return Response(
                        content=bytes(chunks),
                        media_type=content_type,
                        headers={
                            "Cache-Control": "public, max-age=86400",
                            "Access-Control-Allow-Origin": "*",
                            "X-Content-Type-Options": "nosniff",
                            "Content-Security-Policy": "default-src 'none'; sandbox",
                        },
                    )
        except HTTPException:
            raise
        except Exception:
            raise HTTPException(status_code=502, detail="Could not fetch photo")

    raise HTTPException(status_code=502, detail="Too many redirects")


def _to_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _resolve_offer_window(
    starts_at: datetime | None,
    expires_at: datetime | None,
    duration_minutes: int | None,
) -> tuple[datetime | None, datetime | None]:
    now = datetime.now(timezone.utc)
    start_utc = _to_utc(starts_at)
    end_utc = _to_utc(expires_at)
    if end_utc is None and duration_minutes is not None:
        base = start_utc if (start_utc is not None and start_utc > now) else now
        end_utc = base + timedelta(minutes=duration_minutes)
    if end_utc is not None and end_utc <= now:
        raise HTTPException(422, "Offer end time must be in the future.")
    if start_utc is not None and end_utc is not None and end_utc <= start_utc:
        raise HTTPException(422, "Offer end time must be after the start time.")
    return start_utc, end_utc


def expire_stale_offers(db: Session, seller_id: int | None = None) -> int:
    """Automatically revert expired offers back to original_price with zero manual work."""
    now = datetime.now(timezone.utc)
    stmt = (
        select(FoodItem)
        .options(defer(FoodItem.photo))
        .where(
            FoodItem.offer_expires_at.is_not(None),
            FoodItem.offer_expires_at <= now,
        )
    )
    if seller_id is not None:
        stmt = stmt.where(FoodItem.seller_id == seller_id)
    expired_items = list(db.scalars(stmt))
    if not expired_items:
        return 0
    for item in expired_items:
        if item.original_price is not None and item.original_price > item.price:
            item.price = item.original_price
        item.original_price = None
        item.offer_label = None
        item.offer_starts_at = None
        item.offer_expires_at = None
    db.commit()
    return len(expired_items)


def menu_items(
    db: Session, seller_id: int | None = None, *, compact_photos: bool = False
) -> list[dict]:
    expire_stale_offers(db, seller_id=seller_id)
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
    deleted_ids = select(DeletedFoodItem.item_id)
    direct_photo = case(
        (
            or_(
                FoodItem.photo.like("https://%"),
                FoodItem.photo.like("/static/dishes/%"),
            ),
            FoodItem.photo,
        ),
        else_="",
    ).label("direct_photo")
    query = (
        select(FoodItem, User.full_name, sold, FoodItem.photo != "", direct_photo)
        .join(User, FoodItem.seller_id == User.id)
        .outerjoin(order_quantities, FoodItem.id == order_quantities.c.item_id)
        .where(FoodItem.id.notin_(deleted_ids))
        .order_by(sold.desc(), FoodItem.id)
    )
    if seller_id is None or compact_photos:
        query = query.options(defer(FoodItem.photo))
    if seller_id is None:
        query = query.where(
            User.is_active.is_(True),
            User.is_phone_verified.is_(True),
            User.role == "seller",
        )
    else:
        query = query.where(FoodItem.seller_id == seller_id)

    limit = MAX_PUBLIC_MENU_ITEMS if seller_id is None else MAX_SELLER_MENU_ITEMS
    items = []
    use_photo_links = seller_id is None or compact_photos
    now_utc = datetime.now(timezone.utc)
    for item, seller_name, count, has_photo, direct_url in db.execute(query.limit(limit)):
        preview = preview_dinner(seller_name, item.name)
        if not preview:
            inferred_cat = infer_category(item.name)
            preview = {
                "preview_dinner": True,
                "category": inferred_cat,
                "dish": item.name,
                "portion": "Single serving",
            }
        dish_low = preview.get("dish", item.name).lower()
        mismatched_rotti = (
            ("rotti" in dish_low or "roti" in dish_low)
            and "mylankanfoodjournal.com" in (direct_url or "").lower()
        )
        bad_direct = bool(direct_url) and (
            is_unreliable_photo_url(direct_url) or mismatched_rotti
        )
        fallback_photo_url = (
            match_dish_photo(preview.get("dish", item.name), preview.get("category", ""))
            if (not has_photo or bad_direct)
            else ""
        )
        # For Customer public menu (seller_id is None), return direct trusted HTTPS CDN URL
        # to eliminate 0.6s-1.0s DB 307 redirect round-trips per dish photo!
        if (
            use_photo_links
            and direct_url
            and (is_self_hosted_dish_photo(direct_url) or trusted_preview_photo(direct_url))
            and not bad_direct
        ):
            photo_path = direct_url
        elif use_photo_links and fallback_photo_url and (
            is_self_hosted_dish_photo(fallback_photo_url) or trusted_preview_photo(fallback_photo_url)
        ):
            photo_path = fallback_photo_url
        else:
            photo_path = (
                f"/api/food/menu/{item.id}/photo"
                if (has_photo or fallback_photo_url)
                else ""
            )
        if not use_photo_links and not preview_dinner(seller_name, item.name):
            if item.photo.partition(",")[0] in PHOTO_PREFIXES:
                photo_path = item.photo
            elif item.photo.startswith("https://") or fallback_photo_url:
                photo_path = f"/api/food/menu/{item.id}/photo"
            else:
                photo_path = ""
        item_start = _to_utc(item.offer_starts_at)
        item_end = _to_utc(item.offer_expires_at)
        is_future_scheduled = (
            seller_id is None and item_start is not None and item_start > now_utc
        )
        display_price = (
            (item.original_price or item.price) if is_future_scheduled else item.price
        )
        items.append({
            "id": item.id,
            "seller_id": item.seller_id,
            "seller_name": seller_name,
            "name": item.name,
            "price": display_price,
            "original_price": None if is_future_scheduled else item.original_price,
            "offer_label": None if is_future_scheduled else item.offer_label,
            "offer_starts_at": (
                None
                if is_future_scheduled
                else (item_start.isoformat() if item_start else None)
            ),
            "offer_expires_at": (
                None
                if is_future_scheduled
                else (item_end.isoformat() if item_end else None)
            ),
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
    if seller_id is None:
        from app.services.menu_importer import canonical_offer_key

        deduped: list[dict] = []
        seen_idx: dict[tuple[int, frozenset[str], str], int] = {}
        for entry in items:
            ckey = canonical_offer_key(entry["name"])
            if not ckey[0]:
                deduped.append(entry)
                continue
            full_key = (entry["seller_id"], ckey[0], ckey[1])
            prev_i = seen_idx.get(full_key)
            if prev_i is None:
                seen_idx[full_key] = len(deduped)
                deduped.append(entry)
            else:
                prev = deduped[prev_i]
                cand_rank = (
                    1 if entry.get("available") else 0,
                    1 if entry.get("offer_label") or entry.get("original_price") else 0,
                    -int(entry.get("price") or 0),
                    int(entry.get("id") or 0),
                )
                prev_rank = (
                    1 if prev.get("available") else 0,
                    1 if prev.get("offer_label") or prev.get("original_price") else 0,
                    -int(prev.get("price") or 0),
                    int(prev.get("id") or 0),
                )
                if cand_rank > prev_rank:
                    deduped[prev_i] = entry
        return deduped
    return items


def order_response(order: FoodOrder, *, include_address: bool = True) -> dict:
    created = getattr(order, "created_at", None)
    updated = getattr(order, "updated_at", None)
    return {
        "id": order.id,
        "driver_id": order.driver_id,
        "total": sum(line.quantity * line.price for line in order.lines),
        "status": order.status,
        "created_at": created.isoformat() if created is not None else None,
        "updated_at": updated.isoformat() if updated is not None else None,
        **({"address": order.address} if include_address else {}),
        "items": [
            {"id": line.item_id, "name": line.name, "price": line.price, "quantity": line.quantity}
            for line in order.lines
        ],
    }


def _effective_driver_status(
    avail_status: str | None,
    return_at: datetime | None,
    now_utc: datetime,
    order_cutoff_at: datetime | None = None,
) -> tuple[str, datetime | None]:
    effective_status = avail_status or "available"
    effective_return = return_at
    if effective_status in ("unavailable", "break_time") and effective_return is not None:
        rt = (
            effective_return
            if effective_return.tzinfo is not None
            else effective_return.replace(tzinfo=timezone.utc)
        )
        if now_utc >= rt:
            effective_status = "available"
            effective_return = None
    if effective_status == "available" and order_cutoff_at is not None:
        ct = (
            order_cutoff_at
            if order_cutoff_at.tzinfo is not None
            else order_cutoff_at.replace(tzinfo=timezone.utc)
        )
        if now_utc >= ct:
            return "unavailable", None
    return effective_status, effective_return


def _unavailable_rider_error(status: str) -> str:
    if status == "busy":
        return "This rider is currently busy. Please choose another rider or try again shortly."
    if status == "break_time":
        return "This rider is currently on a break. Please choose another rider or try again later."
    return "This rider is currently offline and cannot accept orders."


_MENU_PHOTOS_REPAIRED = False


def _repair_menu_photos_once(db: Session) -> None:
    """One-time idempotent repair on live DB:
    1. Fixes broken 404 photos (e.g. Chicken Parts Curry) and mismatched photos
       on rider-imported menus (e.g. Prawn/Squid Deviled, Noodles, Egg Rotti).
    2. Soft-deletes leftover junk announcement rows (price < 50 / 'place your orders').
    """
    global _MENU_PHOTOS_REPAIRED
    if _MENU_PHOTOS_REPAIRED:
        return
    _MENU_PHOTOS_REPAIRED = True
    try:
        deleted_ids = set(db.scalars(select(DeletedFoodItem.item_id)).all())
        # Never pull multi-MB base64 FoodItem.photo blobs into RAM on 128 MiB container
        all_items = list(
            db.scalars(
                select(FoodItem)
                .options(defer(FoodItem.photo))
                .where(
                    or_(
                        FoodItem.photo.is_(None),
                        FoodItem.photo == "",
                        FoodItem.photo.like("https://%"),
                    )
                )
            ).all()
        )
        if not all_items:
            return
        https_photos = dict(
            db.execute(
                select(FoodItem.id, FoodItem.photo).where(FoodItem.photo.like("https://%"))
            ).all()
        )

        # Build verified reference photo catalog from seller_id == 1 (excluding broken 404s)
        ref_catalog: list[tuple[str, str]] = []
        chicken_curry_photo = ""
        for it in all_items:
            photo_url = https_photos.get(it.id, "")
            if it.id in deleted_ids or not photo_url:
                continue
            if "chicken-parts" in photo_url.lower() or is_unreliable_photo_url(photo_url):
                continue
            if it.seller_id == 1:
                ref_catalog.append((it.name, photo_url))
                if "chicken curry" in it.name.lower() and not chicken_curry_photo:
                    chicken_curry_photo = photo_url

        changed = False
        for it in all_items:
            if it.id in deleted_ids:
                continue
            lower_name = it.name.lower()
            # Clean old junk announcement/header rows
            if it.price < 50 and (
                "place your orders" in lower_name
                or lower_name.endswith("\u00b7 curries \u00b7 single serving")
            ):
                it.available = False
                db.add(DeletedFoodItem(item_id=it.id))
                changed = True
                continue
            # Clean miscategorized/numbered rider-imported items (idempotent)
            if it.seller_id != 1 and " \u00b7 " in it.name:
                parts = [p.strip() for p in it.name.split(" \u00b7 ")]
                if len(parts) == 3:
                    cat, dish, portion = parts
                    # Strip leading list numbers like "11. Pittu" -> "Pittu"
                    cleaned_dish = re.sub(r"^\d+\.\s*", "", dish).strip()
                    if cleaned_dish != dish:
                        dish = " ".join(w.capitalize() for w in cleaned_dish.split())
                    dish_l = dish.lower()
                    cat_l = cat.lower()
                    portion_l = portion.lower()
                    # Fix Bundy-pack per-person single servings imported under Fried Rice / Kotthu
                    if (
                        portion_l == "single serving"
                        and it.price <= 550
                        and cat_l in ("fried rice", "kotthu")
                        and dish_l in ("veg fried rice", "egg fried rice", "chicken fried rice", "chicken kotthu")
                    ):
                        cat = "Bundy packs"
                        dish = " ".join(w.capitalize() for w in dish.split())
                        portion = "Per person"
                    # Fix Curries accidentally placed in Bundy packs
                    elif cat_l == "bundy packs" and any(
                        kw in dish_l for kw in ("chicken parts", "prawn deviled", "prawn devilled", "squid deviled", "squid devilled")
                    ):
                        cat = "Curries"
                        if dish_l == "chicken parts":
                            dish = "Chicken Parts Curry"
                    # Fix Egg Rotti placed in Parotta and curry
                    elif cat_l == "parotta and curry" and "egg rotti" in dish_l:
                        cat = "Pittu, rotti and noodles"
                        dish = "Egg Rotti"
                    # Fix Babath Curry Large -> Full
                    if "babath" in dish_l and portion_l == "large":
                        portion = "Full"
                    new_name = f"{cat} \u00b7 {dish} \u00b7 {portion}"
                    if new_name != it.name:
                        it.name = new_name
                        lower_name = it.name.lower()
                        changed = True
            # Repair broken Chicken Parts Curry photo URL
            cur_photo = https_photos.get(it.id, "")
            if "chicken parts" in lower_name and chicken_curry_photo and cur_photo != chicken_curry_photo:
                it.photo = chicken_curry_photo
                https_photos[it.id] = chicken_curry_photo
                changed = True
                continue
            # Auto-heal empty, flaky-host, or mismatched curry-pan-on-rotti photos
            mismatched_rotti_db = (
                ("rotti" in lower_name or "roti" in lower_name)
                and "mylankanfoodjournal.com" in (cur_photo or "").lower()
            )
            if (not cur_photo or is_unreliable_photo_url(cur_photo) or mismatched_rotti_db):
                parts = [p.strip() for p in it.name.split(" \u00b7 ") if p.strip()]
                cat = normalize_category_name(parts[0]) if len(parts) >= 2 else infer_category(it.name)
                dish = parts[1] if len(parts) >= 2 else it.name
                healed = match_dish_photo(dish, cat, ref_catalog, allow_static_fallback=True)
                if healed and healed != cur_photo:
                    it.photo = healed
                    https_photos[it.id] = healed
                    changed = True
                    continue
            # Re-match rider-imported menus against verified reference catalog
            if it.seller_id != 1 and ref_catalog and cur_photo:
                parts = [p.strip() for p in it.name.split(" \u00b7 ") if p.strip()]
                cat = normalize_category_name(parts[0]) if len(parts) >= 2 else infer_category(it.name)
                dish = parts[1] if len(parts) >= 2 else it.name
                matched = match_dish_photo(dish, cat, ref_catalog)
                if matched and matched != cur_photo:
                    it.photo = matched
                    https_photos[it.id] = matched
                    changed = True

        if changed:
            db.commit()
    except Exception:
        db.rollback()


_MENU_CACHE_TTL_SECONDS = 15.0
_MENU_CACHE: dict[int, tuple[float, dict]] = {}


def invalidate_menu_cache() -> None:
    """Clear the short-lived /api/food/menu response cache after mutations."""
    _MENU_CACHE.clear()


@router.get("/menu")
def get_menu(response: Response, db: Session = Depends(get_db)):
    response.headers["Cache-Control"] = "public, max-age=15, stale-while-revalidate=60"
    bind_key = id(db.get_bind())
    now_mono = time.monotonic()
    cached = _MENU_CACHE.get(bind_key)
    if cached is not None and (now_mono - cached[0]) < _MENU_CACHE_TTL_SECONDS:
        return cached[1]
    _repair_menu_photos_once(db)
    items = menu_items(db)
    active_seller_ids = {item["seller_id"] for item in items}
    drivers = db.execute(
        select(
            User.id,
            User.full_name,
            DriverCatalogGrant.seller_id,
            DriverAvailability.status,
            DriverAvailability.return_at,
            DriverAvailability.order_cutoff_label,
            DriverAvailability.order_cutoff_at,
            DriverAvailability.daily_cutoffs,
            DriverAvailability.updated_at,
        )
        .outerjoin(DriverCatalogGrant, DriverCatalogGrant.driver_id == User.id)
        .outerjoin(DriverAvailability, DriverAvailability.driver_id == User.id)
        .where(User.role == "driver", User.is_active.is_(True), User.is_phone_verified.is_(True))
        .order_by(User.full_name, User.id)
    )
    now_utc = datetime.now(timezone.utc)
    directory = {}
    all_granted_sellers: set[int] = set()
    visible_driver_sellers: set[int] = set()
    for driver_id, name, seller_id, avail_status, return_at, cutoff_label, cutoff_at, daily_cutoffs, avail_updated_at in drivers:
        if seller_id is not None:
            all_granted_sellers.add(seller_id)
        # Hide riders who explicitly logged out (their menu stays saved in DB
        # and reappears immediately when they log back in).
        if avail_status == "logged_out":
            continue
        if (name or "").strip().lower().startswith("qa "):
            continue
        eff_cutoff_label, eff_cutoff_at = resolve_effective_cutoff(
            cutoff_label, cutoff_at, daily_cutoffs, now_utc
        )
        effective_status, effective_return = _effective_driver_status(
            avail_status, return_at, now_utc, eff_cutoff_at
        )
        cutoff_iso = eff_cutoff_at.isoformat() if eff_cutoff_at is not None else None
        avail_updated_utc = _to_utc(avail_updated_at)
        driver = directory.setdefault(
            driver_id,
            {
                "id": driver_id,
                "name": name,
                "seller_ids": [],
                "availability": effective_status,
                "delivery_fee": _customer_delivery_fee(driver_id),
                "return_at": effective_return.isoformat() if effective_return else None,
                "order_cutoff_label": eff_cutoff_label if cutoff_iso else None,
                "order_cutoff_at": cutoff_iso,
                "availability_updated_at": avail_updated_utc.isoformat() if avail_updated_utc else None,
            },
        )
        if (
            seller_id is not None
            and seller_id in active_seller_ids
            and seller_id not in driver["seller_ids"]
        ):
            driver["seller_ids"].append(seller_id)
            visible_driver_sellers.add(seller_id)
    active_drivers = [d for d in directory.values() if d["seller_ids"]]
    # Remove menu items belonging exclusively to logged-out riders
    visible_items = [
        item
        for item in items
        if item["seller_id"] not in all_granted_sellers
        or item["seller_id"] in visible_driver_sellers
    ]
    payload = {"success": True, "items": visible_items, "drivers": active_drivers}
    _MENU_CACHE[bind_key] = (now_mono, payload)
    return payload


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
    effective_photo = (
        photo
        if (photo and not is_unreliable_photo_url(photo))
        else match_dish_photo(name, infer_category(name))
    )
    if is_self_hosted_dish_photo(effective_photo) or trusted_preview_photo(effective_photo):
        return RedirectResponse(
            effective_photo,
            headers={"Cache-Control": "public, max-age=86400"},
        )
    prefix, _, encoded = effective_photo.partition(",")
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
        headers={
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "public, max-age=86400",
        },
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
    fields = data.model_dump(exclude={"id", "seller_id", "offer_duration_minutes"})
    if data.id is None:
        # Serialize additions for one seller so dedup & menu limits stay consistent.
        db.scalar(select(User.id).where(User.id == seller_id).with_for_update())
        from app.services.menu_importer import canonical_offer_key

        deleted_ids = select(DeletedFoodItem.item_id)
        existing_seller_items = list(
            db.scalars(
                select(FoodItem)
                .options(defer(FoodItem.photo))
                .where(
                    FoodItem.seller_id == seller_id,
                    FoodItem.id.notin_(deleted_ids),
                )
                .with_for_update()
            )
        )
        new_key = canonical_offer_key(data.name)
        matched_existing = (
            next(
                (ex for ex in existing_seller_items if canonical_offer_key(ex.name) == new_key),
                None,
            )
            if new_key[0]
            else None
        )
        if matched_existing is not None:
            item = matched_existing
            item.name = data.name
            item.price = data.price
            item.original_price = (
                data.original_price
                if data.original_price is not None and data.original_price > data.price
                else None
            )
            item.offer_label = (data.offer_label or "").strip()[:40] or None
            has_offer = item.original_price is not None or item.offer_label is not None
            if not has_offer:
                item.offer_starts_at = None
                item.offer_expires_at = None
            elif (
                data.offer_starts_at is not None
                or data.offer_expires_at is not None
                or data.offer_duration_minutes is not None
            ):
                start_utc, end_utc = _resolve_offer_window(
                    data.offer_starts_at, data.offer_expires_at, data.offer_duration_minutes
                )
                item.offer_starts_at = start_utc
                item.offer_expires_at = end_utc
            if data.photo is not None and data.photo != "":
                item.photo = data.photo
            item.available = data.available
            item.pickup_address = data.pickup_address
        else:
            if data.photo is None and not allow_missing_photo:
                raise HTTPException(422, "Upload a menu photo.")
            photo_value = data.photo or ""
            if not photo_value:
                catalog = _db_photo_catalog(db)
                cat = preview_dinner("", data.name).get("category") or infer_category(data.name)
                photo_value = match_dish_photo(data.name, cat, catalog)
            fields["photo"] = photo_value
            if len(existing_seller_items) >= MAX_SELLER_MENU_ITEMS:
                raise HTTPException(409, f"A seller can have up to {MAX_SELLER_MENU_ITEMS} menu items.")
            fields["original_price"] = (
                data.original_price
                if data.original_price is not None and data.original_price > data.price
                else None
            )
            fields["offer_label"] = (data.offer_label or "").strip()[:40] or None
            has_offer = fields["original_price"] is not None or fields["offer_label"] is not None
            if has_offer:
                start_utc, end_utc = _resolve_offer_window(
                    data.offer_starts_at, data.offer_expires_at, data.offer_duration_minutes
                )
                fields["offer_starts_at"] = start_utc
                fields["offer_expires_at"] = end_utc
            else:
                fields["offer_starts_at"] = None
                fields["offer_expires_at"] = None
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
        item.original_price = (
            data.original_price
            if data.original_price is not None and data.original_price > data.price
            else None
        )
        item.offer_label = (data.offer_label or "").strip()[:40] or None
        has_offer = item.original_price is not None or item.offer_label is not None
        if not has_offer:
            item.offer_starts_at = None
            item.offer_expires_at = None
        elif (
            data.offer_starts_at is not None
            or data.offer_expires_at is not None
            or data.offer_duration_minutes is not None
        ):
            start_utc, end_utc = _resolve_offer_window(
                data.offer_starts_at, data.offer_expires_at, data.offer_duration_minutes
            )
            item.offer_starts_at = start_utc
            item.offer_expires_at = end_utc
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


def ensure_driver_catalog(
    db: Session, driver: User, *, lock: bool = False, commit: bool = True
) -> dict[int, str]:
    sellers = driver_catalog_sellers(db, driver.id, lock=lock)
    if sellers:
        return sellers
    synthetic_phone = f"rk{driver.id:010d}"[:12]
    kitchen = db.scalar(select(User).where(User.phone == synthetic_phone))
    if kitchen is None:
        base_name = (driver.full_name or "Rider").strip() or "Rider"
        kitchen_name = f"{base_name}'s Menu"[:120]
        kitchen = User(
            full_name=kitchen_name,
            phone=synthetic_phone,
            role="seller",
            is_active=True,
            is_phone_verified=True,
        )
        db.add(kitchen)
        db.flush()
    existing_grant = db.scalar(
        select(DriverCatalogGrant).where(
            DriverCatalogGrant.driver_id == driver.id,
            DriverCatalogGrant.seller_id == kitchen.id,
        )
    )
    if existing_grant is None:
        db.add(DriverCatalogGrant(driver_id=driver.id, seller_id=kitchen.id))
        db.flush()
    if commit:
        db.commit()
    return {kitchen.id: kitchen.full_name}


@router.get("/driver/menu")
def get_driver_menu(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
    compact_photos: bool = False,
):
    require_role(user, "driver")
    sellers = ensure_driver_catalog(db, user)
    return {
        "success": True,
        "sellers": [{"id": seller_id, "name": name} for seller_id, name in sellers.items()],
        "items": [
            item
            for seller_id in sellers
            for item in menu_items(db, seller_id, compact_photos=compact_photos)
        ],
    }


@router.post("/driver/menu")
def save_driver_menu_item(
    data: DriverMenuItemInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = ensure_driver_catalog(db, user, lock=True, commit=False)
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


def _db_photo_catalog(db: Session) -> list[tuple[str, str]]:
    rows = db.execute(
        select(FoodItem.name, FoodItem.photo).where(FoodItem.photo.like("https://%")).limit(300)
    ).all()
    return [(name, photo) for name, photo in rows if trusted_preview_photo(photo)]


class DriverMenuTextImportInput(BaseModel):
    text: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=20000)]


class DriverMenuBulkItemInput(BaseModel):
    name: Annotated[str, StringConstraints(strip_whitespace=True, min_length=2, max_length=120)]
    price: int = Field(strict=True, ge=1, le=1_000_000)
    original_price: int | None = Field(default=None, strict=True, ge=1, le=1_000_000)
    offer_label: str | None = Field(default=None, max_length=40)
    photo: str | None = Field(default=None, max_length=4 * ((MAX_PHOTO_BYTES + 2) // 3) + 32)
    available: bool = True

    @field_validator("photo")
    @classmethod
    def validate_bulk_photo(cls, value: str | None) -> str | None:
        return MenuItemInput.validate_photo(value)


class DriverMenuBulkInput(BaseModel):
    seller_id: UserId | None = None
    pickup_address: Address
    apply_as_offer: bool = False
    offer_label: str | None = Field(default=None, max_length=40)
    offer_starts_at: datetime | None = None
    offer_expires_at: datetime | None = None
    offer_duration_minutes: int | None = Field(default=None, strict=True, ge=15, le=43200)
    items: list[DriverMenuBulkItemInput] = Field(min_length=1, max_length=100)


def _delete_driver_item(item_id: int, user: User, db: Session) -> dict:
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id, lock=True)
    if not sellers:
        raise HTTPException(403, "You have no assigned seller catalogs.")
    item = db.scalar(
        select(FoodItem)
        .where(FoodItem.id == item_id, FoodItem.seller_id.in_(sellers))
        .with_for_update()
    )
    if item is None:
        raise HTTPException(404, "Menu item not found.")
    has_orders = db.scalar(
        select(func.count(FoodOrderLine.id)).where(FoodOrderLine.item_id == item.id)
    )
    if has_orders:
        item.available = False
        db.execute(
            insert(DeletedFoodItem)
            .values(item_id=item.id)
            .on_conflict_do_nothing()
        )
    else:
        db.delete(item)
    db.commit()
    return {"success": True, "deleted_id": item_id}


@router.post("/driver/menu/{item_id}/delete")
def delete_driver_menu_item_post(
    item_id: RouteId,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return _delete_driver_item(item_id, user, db)


@router.delete("/driver/menu/{item_id}")
def delete_driver_menu_item(
    item_id: RouteId,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    return _delete_driver_item(item_id, user, db)


@router.post("/driver/menu/import-text")
def import_driver_menu_text(
    data: DriverMenuTextImportInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = ensure_driver_catalog(db, user)
    if not sellers:
        raise HTTPException(403, "You have no assigned seller catalogs.")
    catalog = _db_photo_catalog(db)
    db.close()
    parsed = parse_menu_text(data.text, catalog, allow_static_fallback=False)
    from app.services.menu_importer import detect_offer_header, fallback_dish_photo
    from app.services.photo_search import fill_missing_photos_online

    fill_missing_photos_online(parsed)
    for item in parsed:
        if not item.get("photo"):
            item["photo"] = fallback_dish_photo(item["dish"], item["category"])
    is_offer, offer_label = detect_offer_header(data.text)
    return {
        "success": True,
        "items": parsed,
        "is_offer": is_offer,
        "offer_label": offer_label,
    }


@router.post("/driver/menu/bulk")
def bulk_save_driver_menu(
    data: DriverMenuBulkInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = ensure_driver_catalog(db, user, lock=True, commit=False)
    if not sellers:
        raise HTTPException(403, "You have no assigned seller catalogs.")
    seller_id = data.seller_id
    if seller_id is None:
        if len(sellers) != 1:
            raise HTTPException(400, "Choose a seller catalog.")
        seller_id = next(iter(sellers))
    if seller_id not in sellers:
        raise HTTPException(403, "That seller catalog is not assigned to you.")
    db.scalar(select(User.id).where(User.id == seller_id).with_for_update())
    deleted_ids = select(DeletedFoodItem.item_id)
    existing_items = list(
        db.scalars(
            select(FoodItem)
            .options(defer(FoodItem.photo))
            .where(
                FoodItem.seller_id == seller_id,
                FoodItem.id.notin_(deleted_ids),
            )
            .with_for_update()
        )
    )
    from app.services.menu_importer import canonical_offer_key

    existing_by_key: dict[tuple[frozenset[str], str], FoodItem] = {}
    for ex in existing_items:
        key = canonical_offer_key(ex.name)
        if key[0]:
            existing_by_key[key] = ex

    catalog = _db_photo_catalog(db)
    created_ids: list[int] = []
    updated_count = 0
    default_label = (data.offer_label or "").strip()[:40] or ("Today's Offer" if data.apply_as_offer else None)
    offer_start, offer_expiry = (
        _resolve_offer_window(
            data.offer_starts_at, data.offer_expires_at, data.offer_duration_minutes
        )
        if data.apply_as_offer
        else (None, None)
    )

    for entry in data.items:
        item_label = (entry.offer_label or "").strip()[:40] or default_label
        match_key = canonical_offer_key(entry.name)
        existing = existing_by_key.get(match_key) if match_key[0] else None
        if existing is not None:
            if data.apply_as_offer:
                base_original = existing.original_price or existing.price
                if entry.price < base_original:
                    existing.original_price = base_original
                elif entry.original_price and entry.original_price > entry.price:
                    existing.original_price = entry.original_price
                existing.price = entry.price
                existing.offer_label = item_label or "Today's Offer"
                existing.offer_starts_at = offer_start
                existing.offer_expires_at = offer_expiry
                existing.available = True
            else:
                # Upsert regular menu item in place so re-pasting/re-scanning never creates duplicate copies
                existing.price = entry.price
                existing.available = entry.available
                existing.pickup_address = data.pickup_address
                if entry.photo:
                    existing.photo = entry.photo
            updated_count += 1
            continue

        if len(existing_items) + len(created_ids) >= MAX_SELLER_MENU_ITEMS:
            raise HTTPException(
                409, f"A seller can have up to {MAX_SELLER_MENU_ITEMS} menu items."
            )
        photo_value = entry.photo or ""
        if not photo_value:
            cat = preview_dinner("", entry.name).get("category") or infer_category(entry.name)
            photo_value = match_dish_photo(entry.name, cat, catalog)
        orig = (
            entry.original_price
            if entry.original_price is not None and entry.original_price > entry.price
            else None
        )
        item = FoodItem(
            seller_id=seller_id,
            name=entry.name,
            price=entry.price,
            original_price=orig,
            offer_label=item_label,
            offer_starts_at=offer_start if item_label else None,
            offer_expires_at=offer_expiry if item_label else None,
            photo=photo_value,
            available=entry.available,
            pickup_address=data.pickup_address,
        )
        db.add(item)
        db.flush()
        created_ids.append(item.id)
        if match_key[0]:
            existing_by_key[match_key] = item
    db.commit()
    return {
        "success": True,
        "created": len(created_ids),
        "updated": updated_count,
        "ids": created_ids,
    }


class CategoryAvailabilityInput(BaseModel):
    category: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=80)]
    available: bool


@router.post("/driver/menu/category-availability")
def set_driver_category_availability(
    data: CategoryAvailabilityInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    """Toggle all dishes in one menu category ON/OFF in a single tap."""
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id, lock=True)
    if not sellers:
        return {"success": True, "updated": 0}
    target_cat = data.category.strip().lower()
    deleted_ids = select(DeletedFoodItem.item_id)
    items = list(
        db.scalars(
            select(FoodItem)
            .options(defer(FoodItem.photo))
            .where(
                FoodItem.seller_id.in_(sellers),
                FoodItem.id.not_in(deleted_ids),
            )
            .with_for_update()
        )
    )
    updated = 0
    for item in items:
        cat = preview_dinner("", item.name or "").get("category") or infer_category(item.name or "")
        if cat.strip().lower() == target_cat and item.available != data.available:
            item.available = data.available
            updated += 1
    db.commit()
    return {"success": True, "updated": updated, "category": data.category, "available": data.available}


@router.post("/driver/menu/clear-offers")
def clear_driver_menu_offers(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id, lock=True)
    if not sellers:
        return {"success": True, "cleared": 0}
    deleted_ids = select(DeletedFoodItem.item_id)
    items = list(
        db.scalars(
            select(FoodItem)
            .options(defer(FoodItem.photo))
            .where(
                FoodItem.seller_id.in_(sellers),
                FoodItem.id.notin_(deleted_ids),
            )
            .with_for_update()
        )
    )
    cleared = 0
    for item in items:
        if (
            item.original_price is not None
            or item.offer_label
            or item.offer_starts_at is not None
            or item.offer_expires_at is not None
        ):
            if item.original_price is not None and item.original_price > item.price:
                item.price = item.original_price
            item.original_price = None
            item.offer_label = None
            item.offer_starts_at = None
            item.offer_expires_at = None
            cleared += 1
    db.commit()
    return {"success": True, "cleared": cleared}


@router.post("/driver/menu/delete-all")
def delete_all_driver_menu_items(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    sellers = driver_catalog_sellers(db, user.id, lock=True)
    if not sellers:
        return {"success": True, "deleted": 0}
    deleted_ids = select(DeletedFoodItem.item_id)
    items = list(
        db.scalars(
            select(FoodItem)
            .options(defer(FoodItem.photo))
            .where(
                FoodItem.seller_id.in_(sellers),
                FoodItem.id.notin_(deleted_ids),
            )
            .with_for_update()
        )
    )
    for item in items:
        item.available = False
        db.add(DeletedFoodItem(item_id=item.id))
    db.commit()
    return {"success": True, "deleted": len(items)}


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
            existing_extra = db.get(FoodOrderExtra, existing.id)
            saved_fee = (
                existing_extra.delivery_fee
                if existing_extra
                else _customer_delivery_fee(existing.driver_id)
            )
            if data.quoted_delivery_fee is not None and data.quoted_delivery_fee != saved_fee:
                raise HTTPException(409, "This order key was already used with a different delivery fee.")
            resp = order_response(existing)
            resp["delivery_fee"] = saved_fee
            resp["note"] = existing_extra.note if existing_extra else None
            return {"success": True, "order": resp}
    deleted_ids = select(DeletedFoodItem.item_id)
    items = list(
        db.scalars(
            select(FoodItem)
            .options(defer(FoodItem.photo))
            .join(User, FoodItem.seller_id == User.id)
            .where(
                FoodItem.id.in_(quantities),
                FoodItem.id.notin_(deleted_ids),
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

    now_utc = datetime.now(timezone.utc)
    effective_prices: dict[int, int] = {}
    for item in items:
        exp_utc = _to_utc(getattr(item, "offer_expires_at", None))
        start_utc = _to_utc(getattr(item, "offer_starts_at", None))
        if exp_utc is not None and exp_utc <= now_utc:
            if item.original_price is not None and item.original_price > item.price:
                item.price = item.original_price
            item.original_price = None
            item.offer_label = None
            item.offer_starts_at = None
            item.offer_expires_at = None
            effective_prices[item.id] = item.price
        elif start_utc is not None and start_utc > now_utc and item.original_price is not None:
            effective_prices[item.id] = item.original_price
        else:
            effective_prices[item.id] = item.price

    if any(quoted_prices.get(item.id, effective_prices[item.id]) != effective_prices[item.id] for item in items):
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
        avail = db.scalar(
            select(DriverAvailability).where(DriverAvailability.driver_id == data.driver_id)
        )
        if avail is not None:
            eff_cutoff_label, eff_cutoff_at = resolve_effective_cutoff(
                getattr(avail, "order_cutoff_label", None),
                getattr(avail, "order_cutoff_at", None),
                getattr(avail, "daily_cutoffs", None),
                now_utc,
            )
            eff_status, _ = _effective_driver_status(
                avail.status, avail.return_at, now_utc, eff_cutoff_at
            )
            if eff_status != "available":
                if (
                    avail.status == "available"
                    and eff_cutoff_at is not None
                    and now_utc >= eff_cutoff_at
                ):
                    lbl = (eff_cutoff_label or "Order").strip()
                    raise HTTPException(
                        409,
                        f"{lbl} orders have closed for this rider. Please try again for the next meal batch.",
                    )
                raise HTTPException(409, _unavailable_rider_error(eff_status))
    else:
        kitchen_drivers = db.execute(
            select(
                User.id,
                DriverAvailability.status,
                DriverAvailability.return_at,
                DriverAvailability.order_cutoff_label,
                DriverAvailability.order_cutoff_at,
                DriverAvailability.daily_cutoffs,
            )
            .join(DriverCatalogGrant, DriverCatalogGrant.driver_id == User.id)
            .outerjoin(DriverAvailability, DriverAvailability.driver_id == User.id)
            .where(
                User.role == "driver",
                User.is_active.is_(True),
                User.is_phone_verified.is_(True),
                DriverCatalogGrant.seller_id == items[0].seller_id,
            )
        ).all()
        if kitchen_drivers and not any(
            _effective_driver_status(
                st, rt, now_utc, resolve_effective_cutoff(cl, ct, dc, now_utc)[1]
            )[0] == "available"
            for _, st, rt, cl, ct, dc in kitchen_drivers
        ):
            raise HTTPException(
                409,
                "All riders for this kitchen are currently unavailable. Please try again later.",
            )

    delivery_fee = _customer_delivery_fee(data.driver_id)
    if data.quoted_delivery_fee is not None and data.quoted_delivery_fee != delivery_fee:
        raise HTTPException(409, "The delivery fee changed. Refresh the menu before ordering.")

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
                price=effective_prices[item.id],
                quantity=quantities[item.id],
            )
            for item in items
        ],
    )
    db.add(order)
    db.flush()
    extra = FoodOrderExtra(
        order_id=order.id,
        note=data.note,
        delivery_fee=delivery_fee,
    )
    db.add(extra)
    result = order_response(order)
    result["delivery_fee"] = extra.delivery_fee
    if extra.note:
        result["note"] = extra.note
    db.commit()
    try:
        from app.models.device_token import DevicePushToken
        from app.services.fcm_push import notify_new_order

        summary = ", ".join(
            f"{line.quantity}x {_short_dish_label(line.name)}" for line in order.lines
        )
        token_q = select(DevicePushToken.token).where(
            DevicePushToken.user_id == order.driver_id
            if order.driver_id is not None
            else DevicePushToken.role == "driver"
        )
        notify_new_order(
            order_id=order.id,
            driver_id=order.driver_id,
            total=result["total"],
            summary=summary,
            driver_tokens=db.scalars(token_q).all(),
        )
    except Exception:
        pass
    return {"success": True, "order": result}


@router.get("/orders")
def get_food_orders(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    hidden_orders = select(HiddenFoodOrder.order_id).where(
        HiddenFoodOrder.user_id == user.id
    )
    if user.role == "customer":
        driver = aliased(User)
        rows = db.execute(
            select(FoodOrder, driver.full_name, driver.phone, FoodOrderExtra, FoodOrderAlert)
            .outerjoin(driver, driver.id == FoodOrder.driver_id)
            .outerjoin(FoodOrderExtra, FoodOrderExtra.order_id == FoodOrder.id)
            .outerjoin(FoodOrderAlert, FoodOrderAlert.order_id == FoodOrder.id)
            .options(selectinload(FoodOrder.lines))
            .where(
                FoodOrder.customer_id == user.id,
                FoodOrder.id.not_in(hidden_orders),
            )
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
                    "delivery_fee": extra.delivery_fee if extra else _customer_delivery_fee(order.driver_id),
                    **({"note": extra.note} if extra and extra.note else {}),
                    **({"rating": extra.rating} if extra and extra.rating is not None else {}),
                    **({"rider_alert": alert.message} if alert and alert.message else {}),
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
                for order, driver_name, driver_phone, extra, alert in rows
            ],
        }
    elif user.role == "seller":
        belongs_to_user = FoodOrder.seller_id == user.id
    else:
        raise HTTPException(403, "This action is unavailable for your account role.")
    orders = db.scalars(
        select(FoodOrder)
        .options(selectinload(FoodOrder.lines))
        .where(belongs_to_user, FoodOrder.id.not_in(hidden_orders))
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


DELETABLE_ORDER_STATUSES = ("delivered", "cancelled")


class DeleteOrdersInput(BaseModel):
    order_ids: list[RouteId] = Field(default_factory=list, max_length=200)
    delete_all: bool = False


def _hide_orders_for_user(
    db: Session,
    *,
    user_id: int,
    ownership_filter,
    data: DeleteOrdersInput,
) -> dict:
    if not data.delete_all and not data.order_ids:
        raise HTTPException(400, "Select at least one completed order to delete.")
    query = select(FoodOrder.id).where(
        ownership_filter,
        FoodOrder.status.in_(DELETABLE_ORDER_STATUSES),
    )
    if not data.delete_all:
        query = query.where(FoodOrder.id.in_(set(data.order_ids)))
    target_ids = list(db.scalars(query).all())
    if not target_ids:
        return {"success": True, "deleted_count": 0, "deleted_ids": []}
    already_hidden = set(
        db.scalars(
            select(HiddenFoodOrder.order_id).where(
                HiddenFoodOrder.user_id == user_id,
                HiddenFoodOrder.order_id.in_(target_ids),
            )
        ).all()
    )
    to_hide = [oid for oid in target_ids if oid not in already_hidden]
    for oid in to_hide:
        db.add(HiddenFoodOrder(user_id=user_id, order_id=oid))
    db.commit()
    return {
        "success": True,
        "deleted_count": len(to_hide),
        "deleted_ids": to_hide,
    }


@router.post("/orders/delete")
def delete_customer_orders(
    data: DeleteOrdersInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "customer")
    return _hide_orders_for_user(
        db,
        user_id=user.id,
        ownership_filter=FoodOrder.customer_id == user.id,
        data=data,
    )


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
        location = db.get(FoodOrderLocation, order.id)
        if location is not None:
            db.delete(location)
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
            deleted_ids = select(DeletedFoodItem.item_id)
            items = db.scalars(
                select(FoodItem)
                .where(
                    FoodItem.id.in_(increases),
                    FoodItem.id.notin_(deleted_ids),
                )
                .with_for_update()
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
    try:
        from app.models.device_token import DevicePushToken
        from app.services.fcm_push import notify_order_status

        notify_order_status(
            order_id=order.id,
            customer_id=order.customer_id,
            status=data.status,
            customer_tokens=db.scalars(
                select(DevicePushToken.token).where(
                    DevicePushToken.user_id == order.customer_id
                )
            ).all(),
        )
    except Exception:
        pass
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
        select(
            FoodOrder,
            User.full_name,
            customer.full_name,
            customer.phone,
            FoodOrderExtra,
            FoodOrderAlert,
        )
        .join(User, User.id == FoodOrder.seller_id)
        .join(customer, customer.id == FoodOrder.customer_id)
        .outerjoin(FoodOrderExtra, FoodOrderExtra.order_id == FoodOrder.id)
        .outerjoin(FoodOrderAlert, FoodOrderAlert.order_id == FoodOrder.id)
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
    for order, seller_name, customer_name, customer_phone, extra, alert in orders:
        can_see_pin = order.driver_id == user.id and order.status == "picked_up"
        record = order_response(order, include_address=can_see_pin)
        record["seller_name"] = seller_name
        record["delivery_fee"] = extra.delivery_fee if extra else _customer_delivery_fee(order.driver_id)
        if extra and extra.note:
            record["note"] = extra.note
        if alert and alert.message:
            record["rider_alert"] = alert.message
        if order.driver_id == user.id:
            record["customer_name"] = customer_name
            if order.status in ("accepted", "ready", "picked_up") and customer_phone:
                record["customer_phone"] = customer_phone
        record["pickup_address"] = order.pickup_address
        if can_see_pin:
            record["latitude"] = order.latitude
            record["longitude"] = order.longitude
        result.append(record)
    response = {"success": True, "orders": result}
    if settings.whatsapp_pilot_driver_id == user.id:
        from app.api.whatsapp_pilot import guest_queue

        response["guest_requests"] = guest_queue(db, user.id)
    return response


class OrderRatingInput(BaseModel):
    rating: int = Field(strict=True, ge=1, le=5)
    review: str | None = Field(default=None, max_length=300)


@router.post("/orders/{order_id}/rate")
def rate_food_order(
    order_id: RouteId,
    data: OrderRatingInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "customer")
    order = db.scalar(
        select(FoodOrder).where(
            FoodOrder.id == order_id, FoodOrder.customer_id == user.id
        )
    )
    if order is None:
        raise HTTPException(404, "Order not found.")
    if order.status != "delivered":
        raise HTTPException(409, "You can rate an order once it is delivered.")
    extra = db.get(FoodOrderExtra, order.id)
    if extra is None:
        extra = FoodOrderExtra(
            order_id=order.id, delivery_fee=_customer_delivery_fee(order.driver_id)
        )
        db.add(extra)
    extra.rating = data.rating
    extra.review = data.review.strip() if data.review and data.review.strip() else None
    extra.rated_at = datetime.now(timezone.utc)
    db.commit()
    return {"success": True, "rating": extra.rating}


@router.get("/driver/earnings")
def get_driver_earnings(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "driver")
    # Included delivery is a customer pricing rule. The rider's existing
    # delivery allocation remains part of the all-in price.
    payout = func.coalesce(func.nullif(FoodOrderExtra.delivery_fee, 0), STANDARD_DELIVERY_FEE)
    lifetime_trips, lifetime_earnings, lifetime_avg_rating = db.execute(
        select(
            func.count(FoodOrder.id),
            func.coalesce(func.sum(payout), 0),
            func.avg(FoodOrderExtra.rating),
        )
        .outerjoin(FoodOrderExtra, FoodOrderExtra.order_id == FoodOrder.id)
        .where(FoodOrder.driver_id == user.id, FoodOrder.status == "delivered")
    ).one()

    rows = db.execute(
        select(FoodOrder, FoodOrderExtra, User.full_name)
        .outerjoin(FoodOrderExtra, FoodOrderExtra.order_id == FoodOrder.id)
        .join(User, User.id == FoodOrder.seller_id)
        .where(FoodOrder.driver_id == user.id, FoodOrder.status == "delivered")
        .order_by(FoodOrder.created_at.desc(), FoodOrder.id.desc())
        .limit(500)
    ).all()

    sl_tz = timezone(timedelta(hours=5, minutes=30))
    today = datetime.now(sl_tz).date()
    day_labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    daily_map = {}
    for offset in range(6, -1, -1):
        d = today - timedelta(days=offset)
        daily_map[d] = {"date": d.isoformat(), "label": day_labels[d.weekday()], "earnings": 0, "trips": 0}

    today_earnings = 0
    today_trips = 0
    week_earnings = 0
    week_trips = 0
    total_earnings = int(lifetime_earnings or 0)
    total_trips = int(lifetime_trips or 0)
    recent = []

    for order, extra, seller_name in rows:
        fee = (extra.delivery_fee if extra else None) or STANDARD_DELIVERY_FEE
        created = order.created_at
        if created.tzinfo is None:
            created = created.replace(tzinfo=timezone.utc)
        order_date = created.astimezone(sl_tz).date()
        if order_date == today:
            today_earnings += fee
            today_trips += 1
        if order_date in daily_map:
            daily_map[order_date]["earnings"] += fee
            daily_map[order_date]["trips"] += 1
            week_earnings += fee
            week_trips += 1
        if len(recent) < 10:
            recent.append({
                "order_id": order.id,
                "seller_name": seller_name,
                "payout": fee,
                "date": order_date.isoformat(),
                "rating": extra.rating if extra else None,
            })

    avg_rating = round(float(lifetime_avg_rating), 2) if lifetime_avg_rating is not None else None
    return {
        "success": True,
        "today_earnings": today_earnings,
        "today_trips": today_trips,
        "week_earnings": week_earnings,
        "week_trips": week_trips,
        "total_earnings": total_earnings,
        "total_trips": total_trips,
        "average_rating": avg_rating,
        "daily": list(daily_map.values()),
        "recent": recent,
    }


@router.get("/driver/history")
def get_driver_history(
    user: User = Depends(get_current_user), db: Session = Depends(get_db)
):
    require_role(user, "driver")
    hidden_orders = select(HiddenFoodOrder.order_id).where(
        HiddenFoodOrder.user_id == user.id
    )
    customer = aliased(User)
    orders = db.execute(
        select(FoodOrder, User.full_name, customer.full_name)
        .join(User, User.id == FoodOrder.seller_id)
        .join(customer, customer.id == FoodOrder.customer_id)
        .options(selectinload(FoodOrder.lines))
        .where(
            FoodOrder.driver_id == user.id,
            FoodOrder.status == "delivered",
            FoodOrder.id.not_in(hidden_orders),
        )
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


@router.post("/driver/orders/delete")
def delete_driver_orders(
    data: DeleteOrdersInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    return _hide_orders_for_user(
        db,
        user_id=user.id,
        ownership_filter=FoodOrder.driver_id == user.id,
        data=data,
    )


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
        try:
            from app.models.device_token import DevicePushToken
            from app.services.fcm_push import notify_order_status

            notify_order_status(
                order_id=order.id,
                customer_id=order.customer_id,
                status=order.status,
                customer_tokens=db.scalars(
                    select(DevicePushToken.token).where(
                        DevicePushToken.user_id == order.customer_id
                    )
                ).all(),
            )
        except Exception:
            pass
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
        if order.driver_id not in (None, user.id) or order.status not in (required, data.status):
            raise HTTPException(409, "The order is unavailable for that action.")
        if order.driver_id is None:
            order.driver_id = user.id
    elif data.status == "picked_up" and order.status == "ready" and order.driver_id in (None, user.id):
        order.driver_id = user.id
    elif data.status == "delivered" and order.driver_id == user.id and order.status in ("accepted", "ready", "picked_up", "delivered"):
        pass
    elif order.driver_id != user.id or order.status not in ("picked_up", data.status):
        raise HTTPException(409, "The order is unavailable for that action.")
    order.status = data.status
    if data.status == "delivered":
        location = db.get(FoodOrderLocation, order.id)
        if location is not None:
            db.delete(location)
    db.commit()
    try:
        from app.models.device_token import DevicePushToken
        from app.services.fcm_push import notify_order_status

        notify_order_status(
            order_id=order.id,
            customer_id=order.customer_id,
            status=data.status,
            customer_tokens=db.scalars(
                select(DevicePushToken.token).where(
                    DevicePushToken.user_id == order.customer_id
                )
            ).all(),
        )
    except Exception:
        pass
    return {"success": True, "status": data.status}


class DriverUnavailableInput(BaseModel):
    remove_item_ids: list[PositiveId] = Field(default_factory=list, max_length=25)
    cancel_order: bool = False
    mark_sold_out: bool = True
    reason: str | None = Field(default=None, max_length=200)


def _short_dish_label(raw_name: str) -> str:
    parts = [p.strip() for p in raw_name.split(" \u00b7 ") if p.strip()]
    if len(parts) == 3:
        dish, portion = parts[1], parts[2]
        return dish if portion.lower() in ("single serving", "single", "standard") else f"{dish} ({portion})"
    return raw_name.strip()


@router.post("/driver/orders/{order_id}/unavailable")
def report_driver_order_unavailable(
    order_id: RouteId,
    data: DriverUnavailableInput,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    require_role(user, "driver")
    order = db.scalar(
        select(FoodOrder)
        .options(selectinload(FoodOrder.lines))
        .where(
            FoodOrder.id == order_id,
            or_(FoodOrder.driver_id.is_(None), FoodOrder.driver_id == user.id),
        )
        .with_for_update()
    )
    if order is None:
        raise HTTPException(404, "Order not found.")
    if order.status not in ("pending", "accepted", "ready", "picked_up"):
        raise HTTPException(409, "Only active orders can be updated.")
    if order.driver_id is None:
        grant = db.scalar(
            select(DriverCatalogGrant).where(
                DriverCatalogGrant.driver_id == user.id,
                DriverCatalogGrant.seller_id == order.seller_id,
            )
        )
        if grant is None and order.status != "ready":
            raise HTTPException(403, "This kitchen is not assigned to you.")
        order.driver_id = user.id

    remove_set = set(data.remove_item_ids)
    removed_lines = [line for line in list(order.lines) if line.item_id in remove_set]
    remaining_lines = [line for line in list(order.lines) if line.item_id not in remove_set]
    should_cancel = data.cancel_order or (bool(remove_set) and not remaining_lines)
    if not should_cancel and not removed_lines:
        raise HTTPException(400, "Select finished items to remove or choose Cancel order.")

    affected_item_ids: set[int] = set()
    if should_cancel:
        # If rider checked specific finished dishes, only mark those Sold Out (never wipe unchecked dishes)
        affected_item_ids = (
            {line.item_id for line in removed_lines}
            if removed_lines
            else {line.item_id for line in order.lines}
        )
        order.status = "cancelled"
        location = db.get(FoodOrderLocation, order.id)
        if location is not None:
            db.delete(location)
        custom_reason = (data.reason or "").strip()
        if removed_lines:
            removed_names = ", ".join(_short_dish_label(l.name) for l in removed_lines)
            alert_msg = (
                f"Cancelled at hotel: {removed_names} finished."
                if not custom_reason
                else f"Cancelled at hotel: {removed_names} finished ({custom_reason})."
            )
        else:
            alert_msg = (
                f"Cancelled at hotel: {custom_reason}."
                if custom_reason
                else "Cancelled at hotel: Ordered food is finished."
            )
        push_title = f"Order #{order.id} Cancelled"
    else:
        affected_item_ids = {line.item_id for line in removed_lines}
        for line in removed_lines:
            order.lines.remove(line)
        db.flush()
        new_total = sum(l.quantity * l.price for l in order.lines)
        removed_names = ", ".join(_short_dish_label(l.name) for l in removed_lines)
        custom_reason = (data.reason or "").strip()
        alert_msg = (
            f"At hotel: {removed_names} finished â€” removed. New food total Rs. {new_total}."
            if not custom_reason
            else f"At hotel: {removed_names} finished ({custom_reason}) â€” removed. New food total Rs. {new_total}."
        )
        push_title = f"Update on Order #{order.id}"

    alert_msg = alert_msg[:300]
    existing_alert = db.get(FoodOrderAlert, order.id)
    now_utc = datetime.now(timezone.utc)
    if existing_alert is None:
        db.add(FoodOrderAlert(order_id=order.id, message=alert_msg, updated_at=now_utc))
    else:
        existing_alert.message = alert_msg
        existing_alert.updated_at = now_utc

    marked_sold_out: list[int] = []
    if data.mark_sold_out and affected_item_ids:
        items_to_flag = db.scalars(
            select(FoodItem).where(
                FoodItem.id.in_(affected_item_ids),
                FoodItem.seller_id == order.seller_id,
            )
        ).all()
        for it in items_to_flag:
            it.available = False
            marked_sold_out.append(it.id)

    db.commit()
    try:
        from app.models.device_token import DevicePushToken
        from app.services.fcm_push import notify_order_issue

        notify_order_issue(
            order_id=order.id,
            customer_id=order.customer_id,
            title=push_title,
            body=alert_msg,
            status=order.status,
            customer_tokens=db.scalars(
                select(DevicePushToken.token).where(
                    DevicePushToken.user_id == order.customer_id
                )
            ).all(),
        )
    except Exception:
        pass
    return {
        "success": True,
        "status": order.status,
        "rider_alert": alert_msg,
        "marked_sold_out": marked_sold_out,
        "order": order_response(order, include_address=False),
    }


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
    updated_at = location.updated_at
    if updated_at.tzinfo is None:
        updated_at = updated_at.replace(tzinfo=timezone.utc)
    if updated_at <= datetime.now(timezone.utc) - LOCATION_FRESHNESS:
        return {"success": True, "enabled": False, "stale": True}
    return {
        "success": True,
        "enabled": True,
        "latitude": location.latitude,
        "longitude": location.longitude,
        "updated_at": updated_at.isoformat(),
    }
