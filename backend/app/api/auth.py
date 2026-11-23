from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from app.database import SessionLocal
from app.schemas.auth import OTPRequest, OTPVerify

from app.services.auth import (
    request_otp,
    verify_registration_otp,
)


router = APIRouter(
    prefix="/api/auth",
    tags=["RUVO Authentication"],
)


def get_db():
    db = SessionLocal()

    try:
        yield db

    finally:
        db.close()


@router.post("/request-otp")
async def request_registration_otp(
    data: OTPRequest,
    db: Session = Depends(get_db),
):
    return await request_otp(
        db=db,
        full_name=data.full_name,
        phone=data.phone,
        role=data.role,
    )


@router.post("/verify-otp")
def verify_registration(
    data: OTPVerify,
    db: Session = Depends(get_db),
):
    return verify_registration_otp(
        db=db,
        phone=data.phone,
        otp=data.otp,
    )