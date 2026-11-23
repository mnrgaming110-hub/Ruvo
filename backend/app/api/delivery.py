import jwt

from fastapi import (
    APIRouter,
    Depends,
    HTTPException,
)
from fastapi.security import HTTPBearer, HTTPAuthorizationCredentials

from sqlalchemy import select
from sqlalchemy.orm import Session

from app.config import settings
from app.database import SessionLocal
from app.models.user import User
from app.models.delivery import DeliveryRequest
from app.schemas.delivery import (
    DeliveryInstructionTranslationRequest,
    DeliveryInstructionTranslationResponse,
    DeliveryRequestCreate,
)
from app.services.translation import (
    TranslationUnavailable,
    translate_delivery_instructions,
)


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
        payload = jwt.decode(
            credentials.credentials,
            settings.jwt_secret,
            algorithms=[settings.jwt_algorithm],
        )

        user_id = int(payload["sub"])
        role = payload.get("role")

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
    request = db.get(DeliveryRequest, request_id)
    if request is None or not (
        (user.role == "customer" and request.customer_id == user.id)
        or (user.role == "driver" and request.driver_id == user.id)
    ):
        raise HTTPException(status_code=404, detail="Delivery request not found.")

    original = request.instructions
    if not original or not original.strip():
        raise HTTPException(status_code=404, detail="No delivery instructions to translate.")

    try:
        translation = translate_delivery_instructions(original, data.language)
    except TranslationUnavailable:
        raise HTTPException(
            status_code=503,
            detail="Translation unavailable. Use the original delivery instructions.",
        ) from None

    return DeliveryInstructionTranslationResponse(original=original, translation=translation)
