import os
from pathlib import Path
import unittest

os.environ.setdefault("DB_PASSWORD", "test-only-password")
os.environ.setdefault("JWT_SECRET", "test-only-jwt-secret")
os.environ.setdefault("OTP_SECRET", "test-only-otp-secret")

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, inspect, text

import app.models  # noqa: F401 - ensure all models register with Base.metadata
from app.database import Base, build_database_url


class HostingMigrationTests(unittest.TestCase):
    BACKEND = Path(__file__).resolve().parent.parent

    def test_build_database_url_normalizes_postgres_and_postgresql_for_neon(self) -> None:
        url = build_database_url("postgres://ruvo_user:secret@ep-cool-123.ap-southeast-1.aws.neon.tech/neondb")
        self.assertEqual(url.drivername, "postgresql+psycopg")
        self.assertEqual(url.host, "ep-cool-123.ap-southeast-1.aws.neon.tech")
        self.assertEqual(url.database, "neondb")
        self.assertEqual(url.query.get("sslmode"), "require")

        url2 = build_database_url(
            "postgresql://ruvo_user:secret@ep-cool-123.ap-southeast-1.aws.neon.tech/neondb?sslmode=verify-full&channel_binding=require"
        )
        self.assertEqual(url2.drivername, "postgresql+psycopg")
        self.assertEqual(url2.query.get("sslmode"), "verify-full")
        self.assertEqual(url2.query.get("channel_binding"), "require")

    def test_build_database_url_preserves_local_fallback(self) -> None:
        url = build_database_url(
            "",
            db_host="localhost",
            db_port=5432,
            db_name="black_delivery",
            db_user="postgres",
            db_password="pw",
            db_sslmode="prefer",
        )
        self.assertEqual(url.drivername, "postgresql+psycopg")
        self.assertEqual(url.host, "localhost")
        self.assertEqual(url.query.get("sslmode"), "prefer")

    def test_empty_db_init_creates_all_tables_with_no_qa_seed_rows(self) -> None:
        mem_engine = create_engine("sqlite:///:memory:")
        Base.metadata.create_all(bind=mem_engine)
        tables = set(inspect(mem_engine).get_table_names())
        required = {
            "users",
            "auth_sessions",
            "otp_verifications",
            "email_otp_verifications",
            "user_emails",
            "user_passwords",
            "driver_availability",
            "device_push_tokens",
            "food_items",
            "food_orders",
            "food_order_lines",
            "driver_catalog_grants",
            "food_order_locations",
            "delivery_requests",
        }
        self.assertTrue(required.issubset(tables), f"Missing tables: {required - tables}")
        with mem_engine.connect() as conn:
            self.assertEqual(conn.execute(text("SELECT COUNT(*) FROM users")).scalar(), 0)
            self.assertEqual(conn.execute(text("SELECT COUNT(*) FROM food_items")).scalar(), 0)

    def test_dockerfile_and_dockerignore_ready_for_hostless(self) -> None:
        dockerfile = (self.BACKEND / "Dockerfile").read_text(encoding="utf-8")
        dockerignore = (self.BACKEND / ".dockerignore").read_text(encoding="utf-8")
        self.assertIn("--host 0.0.0.0", dockerfile)
        self.assertIn("${PORT:-8000}", dockerfile)
        self.assertIn("--workers 1", dockerfile)
        self.assertIn("COPY app ./app", dockerfile)
        self.assertIn("COPY static ./static", dockerfile)
        self.assertIn("!app/ruvo_web/**", dockerignore)
        self.assertIn("!static/**", dockerignore)

    def test_health_endpoint_returns_200_ok_cold(self) -> None:
        from app.main import app

        client = TestClient(app)
        resp = client.get("/health")
        self.assertEqual(resp.status_code, 200)
        body = resp.json()
        self.assertTrue(body.get("success"))
        self.assertEqual(body.get("status"), "ok")


if __name__ == "__main__":
    unittest.main()
