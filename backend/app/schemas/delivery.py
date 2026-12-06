from typing import Literal

from pydantic import BaseModel, Field, field_validator


class DeliveryInstructionTranslationRequest(BaseModel):
    language: Literal["en", "si", "ta"]


class DeliveryInstructionTranslationResponse(BaseModel):
    original: str
    translation: str


class DeliveryRequestCreate(BaseModel):
    pickup_address: str = Field(min_length=3, max_length=500)

    pickup_latitude: float = Field(ge=-90, le=90)
    pickup_longitude: float = Field(ge=-180, le=180)

    destination_address: str = Field(
        min_length=3,
        max_length=500,
    )

    destination_latitude: float = Field(ge=-90, le=90)
    destination_longitude: float = Field(ge=-180, le=180)

    instructions: str | None = Field(
        default=None,
        max_length=2000,
    )

    @field_validator(
        "pickup_address",
        "destination_address",
    )
    @classmethod
    def validate_addresses(cls, value):
        value = value.strip()

        if len(value) < 3:
            raise ValueError("Enter a valid address.")

        return value


class DeliveryRequestResponse(BaseModel):
    success: bool
    request_id: int
    customer_id: int
    driver_id: int | None
    status: str
    pickup_address: str
    destination_address: str
    created_at: str
