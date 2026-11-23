from pydantic import SecretStr
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    app_name: str = "RUVO"
    app_env: str = "development"
    app_debug: bool = True

    db_host: str = "localhost"
    db_port: int = 5432
    db_name: str = "black_delivery"
    db_user: str = "postgres"
    db_password: str

    jwt_secret: str
    otp_secret: str

    jwt_algorithm: str = "HS256"
    access_token_expire_minutes: int = 1440

    otp_expire_minutes: int = 5
    otp_resend_seconds: int = 60
    otp_max_attempts: int = 5

    sms_provider: str = "esms"
    sms_api_token: str = ""
    sms_sender_id: str = ""

    sms_api_url: str = "https://e-sms.lk/api/v3/sms/send"

    textbee_api_key: str = ""
    textbee_device_id: str = ""
    textbee_api_url: str = "https://api.textbee.dev/api/v1"

    openai_api_key: SecretStr = SecretStr("")
    openai_translation_model: str = ""

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        case_sensitive=False,
        extra="ignore"
    )


settings = Settings()
