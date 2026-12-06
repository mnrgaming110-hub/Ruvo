from typing import Literal

from pydantic import BaseModel, Field, SecretStr, field_validator


def _normalize_sl_phone(value: str) -> str:
    value = value.strip().replace(" ", "").replace("-", "")
    if value.startswith("+94"):
        value = value[1:]
    if value.startswith("0"):
        value = "94" + value[1:]
    if len(value) == 9 and value.startswith("7"):
        value = "94" + value
    if not value.isascii() or not value.isdigit() or len(value) != 11 or not value.startswith("94"):
        raise ValueError("Enter a valid Sri Lankan mobile number.")
    if value[2] != "7":
        raise ValueError("Enter a valid Sri Lankan mobile number.")
    return value


class OTPRequest(BaseModel):
    full_name: str = Field(min_length=3, max_length=120)

    phone: str = Field(
        min_length=9,
        max_length=20,
    )

    role: Literal["customer", "driver", "seller"]

    @field_validator("full_name")
    @classmethod
    def validate_name(cls, value):
        value = value.strip()

        if len(value) < 3:
            raise ValueError("Enter your full name.")

        return value

    @field_validator("phone")
    @classmethod
    def validate_phone(cls, value):
        return _normalize_sl_phone(value)


class OTPVerify(BaseModel):
    phone: str = Field(min_length=9, max_length=20)

    otp: str = Field(
        min_length=6,
        max_length=6,
        pattern=r"^[0-9]{6}$",
    )

    @field_validator("phone")
    @classmethod
    def validate_phone(cls, value):
        return _normalize_sl_phone(value)


class AuthResponse(BaseModel):
    success: bool
    message: str
    access_token: str | None = None
    token_type: str = "bearer"
    user_id: int | None = None
    role: str | None = None
    refresh_token: str | None = None


class RefreshRequest(BaseModel):
    refresh_token: SecretStr
    rotation_id: SecretStr | None = None


class PasswordRegisterRequest(BaseModel):
    full_name: str = Field(min_length=3, max_length=120)
    phone: str = Field(min_length=9, max_length=12)
    password: SecretStr
    role: Literal["customer", "driver", "seller"]

    @field_validator("full_name")
    @classmethod
    def validate_name(cls, value: str) -> str:
        return OTPRequest.validate_name(value)

    @field_validator("phone")
    @classmethod
    def validate_phone(cls, value: str) -> str:
        return OTPRequest.validate_phone(value)

    @field_validator("password")
    @classmethod
    def validate_password(cls, value: SecretStr) -> SecretStr:
        raw = value.get_secret_value()
        if len(raw) < 6 or len(raw) > 128:
            raise ValueError("Password must be between 6 and 128 characters.")
        return value


class PasswordLoginRequest(BaseModel):
    phone: str = Field(min_length=9, max_length=12)
    password: SecretStr
    role: Literal["customer", "driver", "seller"]

    @field_validator("phone")
    @classmethod
    def validate_phone(cls, value: str) -> str:
        return OTPRequest.validate_phone(value)

    @field_validator("password")
    @classmethod
    def validate_password(cls, value: SecretStr) -> SecretStr:
        raw = value.get_secret_value()
        if len(raw) < 6 or len(raw) > 128:
            raise ValueError("Password must be between 6 and 128 characters.")
        return value


class EmailOTPRequest(BaseModel):
    full_name: str = Field(default="", max_length=120)
    email: str = Field(min_length=5, max_length=254)
    phone: str = Field(min_length=9, max_length=20)
    role: Literal["customer", "driver", "seller"]
    mode: Literal["auto", "login", "signup"] = "auto"

    @field_validator("full_name")
    @classmethod
    def validate_name(cls, value: str) -> str:
        return value.strip()

    @field_validator("email")
    @classmethod
    def validate_email(cls, value: str) -> str:
        cleaned = value.strip().lower()
        local, sep, domain = cleaned.partition("@")
        if not sep or not local or "." not in domain or " " in cleaned:
            raise ValueError("Enter a valid email address.")
        return cleaned

    @field_validator("phone")
    @classmethod
    def validate_phone(cls, value: str) -> str:
        return OTPRequest.validate_phone(value)


class EmailOTPVerify(BaseModel):
    email: str = Field(min_length=5, max_length=254)
    otp: str = Field(min_length=6, max_length=6, pattern=r"^[0-9]{6}$")

    @field_validator("email")
    @classmethod
    def validate_email(cls, value: str) -> str:
        return EmailOTPRequest.validate_email(value)
