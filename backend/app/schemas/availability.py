from datetime import datetime, time
from typing import Literal

from pydantic import BaseModel, Field, model_validator


class AvailabilityUpdate(BaseModel):
    status: Literal[
        "available",
        "unavailable",
        "break_time",
        "emergency_off",
        "busy",
    ]

    return_at: datetime | None = None

    working_days: list[bool] = Field(
        default_factory=lambda: [True] * 7
    )

    start_time: time = time(8, 0)
    end_time: time = time(20, 0)

    @model_validator(mode="after")
    def validate_settings(self):
        if len(self.working_days) != 7:
            raise ValueError(
                "Working days must contain exactly seven values."
            )

        if self.start_time == self.end_time:
            raise ValueError(
                "Start and end times cannot be identical."
            )

        if self.return_at is not None and self.return_at.tzinfo is None:
            raise ValueError(
                "Return date and time must include timezone information."
            )

        if self.status == "break_time" and self.return_at is None:
            raise ValueError(
                "A return date and time are required."
            )

        if self.status == "emergency_off" and self.return_at:
            raise ValueError(
                "Emergency Off requires manual reactivation."
            )

        return self


class AvailabilityResponse(BaseModel):
    success: bool
    driver_id: int
    status: str
    return_at: datetime | None
    working_days: list[bool]
    start_time: time
    end_time: time
    updated_at: datetime
