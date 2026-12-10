from datetime import time
from typing import Literal

from pydantic import Field, PositiveInt, SecretStr, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "RUVO"
    app_env: str = "development"
    app_debug: bool = True
    cloud_role: Literal["active", "standby"] = "active"
    db_pool_size: int = Field(default=2, ge=1, le=10)
    db_max_overflow: int = Field(default=1, ge=0, le=5)
    cloud_secure_db: bool = False
    memory_guard_enabled: bool = False
    memory_guard_max_inflight: int = Field(default=12, ge=2, le=40)
    memory_guard_heavy_inflight: int = Field(default=1, ge=1, le=4)
    memory_guard_warn_percent: int = Field(default=75, ge=50, le=90)
    memory_guard_critical_percent: int = Field(default=90, ge=70, le=98)
    web_app_origin: str = ""
    whatsapp_pilot_driver_id: int = 0
    whatsapp_pilot_origin: str = ""
    whatsapp_pilot_cutoff: time | None = None
    whatsapp_pilot_pickup_stops: tuple[str, ...] = ()

    db_host: str = "localhost"
    db_port: int = 5432
    db_name: str = "black_delivery"
    db_user: str = "postgres"
    db_password: str
    db_sslmode: Literal["disable", "allow", "prefer", "require", "verify-ca", "verify-full"] = "prefer"

    db_sslrootcert: str = ""

    jwt_secret: str
    otp_secret: str

    jwt_algorithm: str = "HS256"
    access_token_expire_minutes: int = 1440

    otp_expire_minutes: int = 5
    otp_resend_seconds: int = 30
    otp_max_attempts: int = 5
    otp_requests_per_account_10m: PositiveInt = 5
    otp_requests_per_ip_hour: PositiveInt = 25
    otp_requests_global_hour: PositiveInt = 100
    translation_requests_per_account_hour: PositiveInt = 20
    translation_requests_global_hour: PositiveInt = 200

    otp_channel: Literal["auto", "whatsapp", "sms"] = "auto"

    whatsapp_api_version: str = "v21.0"
    whatsapp_phone_number_id: str = ""
    whatsapp_access_token: SecretStr = SecretStr("")
    whatsapp_otp_template_name: str = "ruvo_otp"
    whatsapp_otp_template_language: str = "en_US"
    whatsapp_otp_include_copy_button: bool = True
    whatsapp_otp_mode: Literal["template", "text"] = "template"

    smtp_host: str = ""
    smtp_port: int = 587
    smtp_user: str = ""
    smtp_password: SecretStr = SecretStr("")
    smtp_from_email: str = ""
    smtp_use_ssl: bool = False
    brevo_api_key: SecretStr = SecretStr("")

    sms_provider: str = "esms"
    sms_api_token: str = ""
    sms_sender_id: str = ""

    sms_api_url: str = "https://e-sms.lk/api/v3/sms/send"

    textbee_api_key: str = ""
    textbee_device_id: str = ""
    textbee_api_url: str = "https://api.textbee.dev/api/v1"
    notifylk_user_id: str = ""
    notifylk_api_key: str = ""
    notifylk_sender_id: str = ""

    openai_api_key: SecretStr = SecretStr("")
    openai_translation_model: str = ""
    openai_menu_scan_model: str = ""
    gemini_api_key: SecretStr = SecretStr("")
    gemini_menu_scan_model: str = "gemini-3.8-flash"
    pixabay_api_key: SecretStr = SecretStr("")
    pexels_api_key: SecretStr = SecretStr("")

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
        hide_input_in_errors=True,
        extra="ignore"
    )

    @model_validator(mode="after")
    def require_deployment_secrets(self) -> "Settings":
        if self.app_env in {"staging", "production"} and (
            not self.jwt_secret.strip() or not self.otp_secret.strip()
        ):
            raise ValueError("JWT_SECRET and OTP_SECRET must be set for staging or production.")
        if self.memory_guard_warn_percent >= self.memory_guard_critical_percent:
            raise ValueError("Memory warning threshold must be below critical threshold")
        if self.cloud_role == "standby" or self.cloud_secure_db:
            if self.app_env not in {"staging", "production"} or self.app_debug:
                raise ValueError("Cloud safety mode requires staging/production and APP_DEBUG=false")
            if self.db_sslmode != "verify-full":
                raise ValueError("Cloud safety mode requires DB_SSLMODE=verify-full")
            if not self.db_password.strip() or not self.db_host.strip():
                raise ValueError("Cloud database credentials must be configured")
        return self


settings = Settings()
