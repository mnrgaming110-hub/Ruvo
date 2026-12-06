from hashlib import sha256

import jwt

from fastapi import (
    APIRouter,
    Depends,
    HTTPException,
)
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials

from sqlalchemy import select
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from app.config import settings
from app.core.security import decode_access_token
from app.database import SessionLocal
from app.models.user import User
from app.models.delivery import DeliveryInstructionTranslation, DeliveryRequest
from app.schemas.delivery import (
    DeliveryInstructionTranslationRequest,
    DeliveryInstructionTranslationResponse,
    DeliveryRequestCreate,
)
from app.services.translation import (
    TranslationUnavailable,
    translate_delivery_instructions,
)
from app.services.usage_limits import reserve_usage


router = APIRouter(
    prefix="/api/deliveries",
    tags=["RUVO Delivery Requests"],
)

security = HTTPBearer()


def get_db():
    db = SessionLocal()

    try:
        yield db
    finally:
        db.close()


def get_current_user(
    credentials: HTTPAuthorizationCredentials = Depends(security),
    db: Session = Depends(get_db),
):
    try:
        user_id, role = decode_access_token(credentials.credentials, db)

    except (
        jwt.InvalidTokenError,
        KeyError,
        TypeError,
        ValueError,
    ):
        raise HTTPException(
            status_code=401,
            detail="Invalid or expired authentication token.",
            headers={"WWW-Authenticate": "Bearer"},
        )

    user = db.get(User, user_id)

    if (
        not user
        or not user.is_active
        or not user.is_phone_verified
        or user.role != role
    ):
        raise HTTPException(
            status_code=403,
            detail="Account is inactive or unverified.",
        )

    return user


@router.post("")
def create_delivery_request(
    data: DeliveryRequestCreate,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if user.role != "customer":
        raise HTTPException(
            status_code=403,
            detail="Only customers can create delivery requests.",
        )

    request = DeliveryRequest(
        customer_id=user.id,
        pickup_address=data.pickup_address,
        pickup_latitude=data.pickup_latitude,
        pickup_longitude=data.pickup_longitude,
        destination_address=data.destination_address,
        destination_latitude=data.destination_latitude,
        destination_longitude=data.destination_longitude,
        instructions=data.instructions,
        status="pending",
    )

    try:
        db.add(request)
        db.commit()
        db.refresh(request)

    except Exception:
        db.rollback()

        raise HTTPException(
            status_code=500,
            detail="Unable to create delivery request.",
        )

    return {
        "success": True,
        "message": "Delivery request created successfully.",
        "request_id": request.id,
        "customer_id": request.customer_id,
        "driver_id": request.driver_id,
        "status": request.status,
        "pickup_address": request.pickup_address,
        "destination_address": request.destination_address,
        "created_at": request.created_at.isoformat(),
    }


@router.get("/my")
def get_my_delivery_requests(
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    if user.role != "customer":
        raise HTTPException(
            status_code=403,
            detail="Only customers can access this endpoint.",
        )

    requests = db.scalars(
        select(DeliveryRequest)
        .where(DeliveryRequest.customer_id == user.id)
        .order_by(DeliveryRequest.created_at.desc())
        .limit(100)
    ).all()

    return {
        "success": True,
        "count": len(requests),
        "requests": [
            {
                "request_id": item.id,
                "driver_id": item.driver_id,
                "status": item.status,
                "pickup_address": item.pickup_address,
                "destination_address": item.destination_address,
                "created_at": item.created_at.isoformat(),
            }
            for item in requests
        ],
    }


def lock_translation_order(db: Session, request_id: int, user: User) -> DeliveryRequest:
    owner = {
        "customer": DeliveryRequest.customer_id,
        "driver": DeliveryRequest.driver_id,
    }.get(user.role)
    if owner is not None:
        try:
            order = db.scalar(
                select(DeliveryRequest)
                .where(DeliveryRequest.id == request_id, owner == user.id)
                .with_for_update(nowait=True)
                .execution_options(populate_existing=True)
            )
        except OperationalError as exc:
            if getattr(exc.orig, "sqlstate", None) != "55P03":
                raise
            raise HTTPException(409, "Delivery request is busy. Try again shortly.") from None
        if order is not None:
            return order
    raise HTTPException(status_code=404, detail="Delivery request not found.")


@router.post(
    "/{request_id}/instructions/translate",
    response_model=DeliveryInstructionTranslationResponse,
)
def translate_instructions(
    request_id: int,
    data: DeliveryInstructionTranslationRequest,
    user: User = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    request = lock_translation_order(db, request_id, user)
    original = request.instructions
    if not original or not original.strip():
        raise HTTPException(status_code=404, detail="No delivery instructions to translate.")

    note_digest = sha256(original.encode("utf-8")).hexdigest()
    cached = db.get(DeliveryInstructionTranslation, (request_id, data.language))
    if cached is not None and cached.note_digest == note_digest:
        return DeliveryInstructionTranslationResponse(
            original=original, translation=cached.translation
        )

    reserve_usage(
        db, "translation_account", str(user.id),
        settings.translation_requests_per_account_hour, 3600,
    )
    reserve_usage(
        db, "translation_global", "",
        settings.translation_requests_global_hour, 3600,
    )
    # Release the shared budget lock before waiting on the provider. Keep
    # this reservation even if the provider call fails.
    db.commit()

    try:
        translation = translate_delivery_instructions(original, data.language)
    except TranslationUnavailable:
        raise HTTPException(
            status_code=503,
            detail="Translation unavailable. Use the original delivery instructions.",
        ) from None

    request = lock_translation_order(db, request_id, user)
    if request.instructions != original:
        raise HTTPException(status_code=409, detail="Delivery instructions changed. Try again.")
    cached = db.get(
        DeliveryInstructionTranslation, (request_id, data.language), populate_existing=True
    )
    if cached is not None and cached.note_digest == note_digest:
        return DeliveryInstructionTranslationResponse(
            original=original, translation=cached.translation
        )

    if cached is None:
        cached = DeliveryInstructionTranslation(delivery_id=request_id, language=data.language)
        db.add(cached)
    cached.note_digest = note_digest
    cached.translation = translation
    db.commit()
    return DeliveryInstructionTranslationResponse(original=original, translation=translation)
