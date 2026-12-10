from app.config import Settings
from pydantic import ValidationError
import pytest

def test_standby_requires_verified_tls():
    values = dict(app_env="staging", app_debug=False, cloud_role="standby",
                  db_host="db.example.com", db_password="test-only",
                  jwt_secret="test-only", otp_secret="test-only")
    with pytest.raises(ValidationError):
        Settings(_env_file=None, db_sslmode="require", **values)
    assert Settings(_env_file=None, db_sslmode="verify-full",
                    db_sslrootcert="/etc/ssl/certs/ca-certificates.crt",
                    **values).db_sslrootcert.endswith(".crt")
