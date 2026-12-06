import os

# Provide deterministic test-only defaults when running pytest locally/CI
# without an external .env file. Never overrides already-configured values.
os.environ.setdefault("DB_PASSWORD", "pytest-local-db-password")
os.environ.setdefault("JWT_SECRET", "pytest-local-jwt-secret-key-32-bytes-min")
os.environ.setdefault("OTP_SECRET", "pytest-local-otp-secret-key-32-bytes-min")
