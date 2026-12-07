from contextlib import ExitStack
from os import getenv
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from unittest.mock import AsyncMock, patch

from fastapi.testclient import TestClient
from sqlalchemy import create_engine, delete, select, update
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import sessionmaker

from app.config import settings
from app.core.security import create_access_token, verify_otp_hash
from app.database import Base, SessionLocal as DefaultSessionLocal
from app.main import app
from app.models.delivery import DeliveryRequest
from app.models.otp import OTPVerification
from app.models.user import User
from app.services.sms import SMSDeliveryError
from app.services.translation import TranslationUnavailable
from app.services.usage_limits import UsageWindow


class ProviderLimitsTest(TestCase):
    def setUp(self):
        self._stack = ExitStack()
        self._use_pg = getenv("RUVO_PROVIDER_LIMITS_TEST") == "1"
        if self._use_pg:
            self.session_factory = DefaultSessionLocal
            return

        self._tmpdir = self._stack.enter_context(TemporaryDirectory())
        db_path = Path(self._tmpdir) / "provider_limits.db"
        self._engine = create_engine(
            f"sqlite:///{db_path.as_posix()}",
            connect_args={"check_same_thread": False},
        )
        Base.metadata.create_all(bind=self._engine)
        self.session_factory = sessionmaker(
            bind=self._engine, autoflush=False, autocommit=False
        )
        self._stack.enter_context(patch("app.database.engine", self._engine))
        self._stack.enter_context(patch("app.main.engine", self._engine))
        self._stack.enter_context(patch("app.database.SessionLocal", self.session_factory))
        self._stack.enter_context(patch("app.api.auth.SessionLocal", self.session_factory))
        self._stack.enter_context(patch("app.api.delivery.SessionLocal", self.session_factory))

    def tearDown(self):
        if not self._use_pg:
            self._engine.dispose()
        self._stack.close()

    def test_resend_replaces_code_only_after_sms_acceptance(self):
        phone = "94700000009"
        with (
            TestClient(app, client=("192.0.2.19", 12345)) as client,
            patch("app.services.auth.generate_otp", side_effect=["123456", "234567", "345678"]),
            patch("app.services.auth.send_otp_sms", new_callable=AsyncMock) as sms,
            patch.object(settings, "otp_resend_seconds", 0),
            patch.object(settings, "otp_channel", "sms"),
        ):
            sms.side_effect = [{}, SMSDeliveryError("SMS unavailable"), {}]

            def issue():
                return client.post(
                    "/api/auth/request-otp",
                    json={"phone": phone, "full_name": "Test Rider", "role": "driver"},
                )

            def matches(code):
                with self.session_factory() as db:
                    record = db.scalars(
                        select(OTPVerification).where(OTPVerification.phone == phone)
                    ).one()
                    return verify_otp_hash(phone, code, record.otp_hash)

            self.assertEqual(issue().status_code, 200)
            self.assertEqual(issue().status_code, 503)
            self.assertTrue(matches("123456"))
            self.assertEqual(issue().status_code, 200)
            self.assertFalse(matches("123456"))
            self.assertTrue(matches("345678"))

    def test_provider_controls(self):
        with (
            TestClient(app, client=("192.0.2.10", 12345)) as client,
            patch("app.services.auth.send_otp_sms", new_callable=AsyncMock) as sms,
            patch("app.api.delivery.translate_delivery_instructions") as translate,
            patch.multiple(
                settings,
                otp_channel="sms",
                otp_requests_per_ip_hour=2,
                otp_requests_global_hour=3,
                translation_requests_per_account_hour=3,
                translation_requests_global_hour=3,
            ),
        ):
            self.assertEqual(client.get("/health/db").status_code, 200)

            def issue(phone, role="customer", **kwargs):
                return client.post(
                    "/api/auth/request-otp",
                    json={"phone": phone, "full_name": "Test Person", "role": role},
                    **kwargs,
                )

            with self.session_factory.begin() as db:
                user = User(
                    phone="94700000001", full_name="Test Customer",
                    role="customer", is_phone_verified=True,
                )
                db.add(user)
                other_user = User(
                    phone="94700000003", full_name="Another Customer",
                    role="customer", is_phone_verified=True,
                )
                db.add(other_user)
                db.flush()
                user_id = user.id
                other_user_id = other_user.id
                orders = [
                    DeliveryRequest(
                        customer_id=user_id, instructions=note,
                        pickup_address="Test pickup", destination_address="Test destination",
                        pickup_latitude=0, pickup_longitude=0,
                        destination_latitude=0, destination_longitude=0,
                    )
                    for note in ["Call at the gate", "Leave at the desk"]
                ]
                db.add_all(orders)
                db.flush()
                order_id, other_order_id = [order.id for order in orders]

            registered = issue("0700000001")
            self.assertEqual(registered.status_code, 200)
            self.assertEqual(issue("+94700000001").status_code, 429)
            code = sms.await_args.args[1]
            sign_in = client.post(
                "/api/auth/verify-otp", json={"phone": "94700000001", "otp": code}
            )
            self.assertEqual(sign_in.status_code, 200)
            unregistered = issue("0700000002")
            self.assertEqual(unregistered.status_code, 200)
            self.assertEqual(registered.json(), unregistered.json())
            self.assertEqual(issue("9470000000６").status_code, 422)
            self.assertEqual(
                issue("0700000003", headers={"X-Forwarded-For": "192.0.2.11"}).status_code,
                429,
            )
            with TestClient(app, client=("192.0.2.11", 12345)) as second_client:
                mismatch = second_client.post(
                    "/api/auth/request-otp",
                    json={"phone": "0700000003", "full_name": "Test Person", "role": "seller"},
                )
                self.assertEqual(mismatch.status_code, 200)
                self.assertEqual(mismatch.json(), registered.json())
                denied = second_client.post(
                    "/api/auth/request-otp",
                    json={"phone": "0700000004", "full_name": "Test Person", "role": "seller"},
                )
                self.assertEqual(denied.status_code, 429)
            self.assertEqual(sms.await_count, 3)

            translate.side_effect = ["First translation", "Updated translation", TranslationUnavailable]
            headers = {"Authorization": f"Bearer {sign_in.json()['access_token']}"}

            def translated(order=order_id, language="si", auth=headers):
                return client.post(
                    f"/api/deliveries/{order}/instructions/translate",
                    json={"language": language}, headers=auth,
                )

            other_token = create_access_token(other_user_id, "customer")
            self.assertEqual(
                translated(auth={"Authorization": f"Bearer {other_token}"}).status_code,
                404,
            )
            if self._use_pg:
                with self.session_factory.begin() as db:
                    db.get(DeliveryRequest, order_id, with_for_update=True)
                    self.assertEqual(translated().status_code, 409)
            else:
                class _PgLockOrig(Exception):
                    sqlstate = "55P03"

                with patch(
                    "sqlalchemy.orm.session.Session.scalar",
                    side_effect=OperationalError("SELECT FOR UPDATE NOWAIT", {}, _PgLockOrig()),
                ):
                    self.assertEqual(translated().status_code, 409)
            self.assertEqual(translate.call_count, 0)
            self.assertEqual(translated().json()["translation"], "First translation")
            self.assertEqual(translated().json()["translation"], "First translation")
            with self.session_factory.begin() as db:
                db.execute(
                    update(DeliveryRequest).where(DeliveryRequest.id == order_id)
                    .values(instructions="Use the side gate")
                )
            self.assertEqual(translated().json()["translation"], "Updated translation")
            self.assertEqual(translated(other_order_id).status_code, 503)
            self.assertEqual(translated(other_order_id).status_code, 429)
            self.assertEqual(translated().status_code, 200)
            self.assertEqual(translate.call_count, 3)

            # Restore only the account allowance to verify the independent global cap.
            with self.session_factory.begin() as db:
                db.execute(
                    delete(UsageWindow).where(
                        UsageWindow.scope == "translation_account",
                        UsageWindow.subject == str(user_id),
                    )
                )
            self.assertEqual(translated(language="ta").status_code, 429)
            self.assertEqual(translate.call_count, 3)
