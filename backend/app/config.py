from datetime import time
from typing import Literal

from pydantic import PositiveInt, SecretStr, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


DEFAULT_PUBLIC_BASE_URL = "https://getruvo.vercel.app"


class Settings(BaseSettings):
    app_name: str = "RUVO"
    app_env: str = "development"
    app_debug: bool = True
    web_app_origin: str = ""
    app_origin: str = ""
    ga_measurement_id: str = ""
    google_site_verification: str = "dZ4Drzx_-KXcTI-Ra_lnKXDUqRbFqbaz22tcSbJbq3g"
    android_app_sha256_fingerprints: str = (
        "41:7D:8C:73:B9:03:55:82:F6:A1:A6:B8:E9:3A:29:BD:A5:D0:4C:D2:29:E8:33:EE:D6:75:B9:D9:BF:0E:7E:3E"
    )
    support_whatsapp: str = ""
    support_email: str = ""
    admin_dashboard_key: SecretStr = SecretStr("")
    whatsapp_pilot_driver_id: int = 0
    whatsapp_pilot_origin: str = ""
    whatsapp_pilot_cutoff: time | None = None
    whatsapp_pilot_pickup_stops: tuple[str, ...] = ()

    database_url: str = ""
    db_host: str = "localhost"
    db_port: int = 5432
    db_name: str = "black_delivery"
    db_user: str = "postgres"
    db_password: str = ""
    db_sslmode: Literal["disable", "allow", "prefer", "require", "verify-ca", "verify-full"] = "prefer"

    jwt_secret: str
    otp_secret: str

    jwt_algorithm: str = "HS256"
    access_token_expire_minutes: int = 1440

    otp_expire_minutes: int = 5
    otp_resend_seconds: int = 90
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

    @property
    def public_base_url(self) -> str:
        return (self.web_app_origin or DEFAULT_PUBLIC_BASE_URL).rstrip("/")

    @property
    def app_base_url(self) -> str:
        return (self.app_origin or self.public_base_url).rstrip("/")

    @model_validator(mode="after")
    def require_deployment_secrets(self) -> "Settings":
        if self.app_env in {"staging", "production"}:
            if not self.jwt_secret.strip() or not self.otp_secret.strip():
                raise ValueError("JWT_SECRET and OTP_SECRET must be set for staging or production.")
            if not self.database_url.strip() and not self.db_password.strip():
                raise ValueError("DATABASE_URL or DB_PASSWORD must be set for staging or production.")
        return self


settings = Settings()
