import os
import sys
import types
import unittest
from unittest.mock import patch

from app.services import fcm_push


class _DummyObj:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)


class FcmPushTests(unittest.TestCase):
    def setUp(self) -> None:
        fcm_push._firebase_initialized = False
        fcm_push._firebase_available = False

    def tearDown(self) -> None:
        fcm_push._firebase_initialized = False
        fcm_push._firebase_available = False

    def test_firebase_push_ready_stays_false_on_repeated_calls_without_creds(self) -> None:
        with patch.dict(os.environ, {}, clear=True):
            self.assertFalse(fcm_push.firebase_push_ready())
            self.assertFalse(fcm_push.firebase_push_ready())

    def test_ring_event_sends_android_data_only_and_ios_apns_alert(self) -> None:
        sent_multicast: list[_DummyObj] = []
        sent_topic: list[_DummyObj] = []

        fake_messaging = types.SimpleNamespace(
            AndroidConfig=lambda **kw: _DummyObj(**kw),
            AndroidNotification=lambda **kw: _DummyObj(**kw),
            APNSConfig=lambda **kw: _DummyObj(**kw),
            APNSPayload=lambda **kw: _DummyObj(**kw),
            Aps=lambda **kw: _DummyObj(**kw),
            ApsAlert=lambda **kw: _DummyObj(**kw),
            Notification=lambda **kw: _DummyObj(**kw),
            MulticastMessage=lambda **kw: _DummyObj(**kw),
            Message=lambda **kw: _DummyObj(**kw),
            send_each_for_multicast=lambda msg: (
                sent_multicast.append(msg)
                or types.SimpleNamespace(success_count=0, failure_count=0, responses=[])
            ),
            send=lambda msg: sent_topic.append(msg),
        )
        fake_firebase_admin = types.SimpleNamespace(messaging=fake_messaging)

        fcm_push._firebase_initialized = True
        fcm_push._firebase_available = True

        with patch.dict(
            sys.modules,
            {
                "firebase_admin": fake_firebase_admin,
                "firebase_admin.messaging": fake_messaging,
            },
        ):
            fcm_push._send_topic_or_tokens(
                title="New RUVO Order #99",
                body="Chicken Kottu · Rs. 730",
                topic="ruvo_driver_7",
                tokens=["android-or-ios-token-1"],
                data={"type": "new_order", "order_id": "99"},
            )

        self.assertEqual(len(sent_multicast), 1)
        self.assertEqual(len(sent_topic), 1)
        for msg in (sent_multicast[0], sent_topic[0]):
            self.assertEqual(msg.android.priority, "high")
            # Must be Android data-only so RuvoFirebaseMessagingService wakes on lock screen / killed app
            self.assertIsNone(msg.notification)
            self.assertEqual(msg.data["title"], "New RUVO Order #99")
            self.assertEqual(msg.data["body"], "Chicken Kottu · Rs. 730")
            # iOS still receives full native APNs alert + sound
            self.assertEqual(msg.apns.headers["apns-priority"], "10")
            self.assertEqual(msg.apns.headers["apns-push-type"], "alert")
            self.assertEqual(msg.apns.payload.aps.alert.title, "New RUVO Order #99")
            self.assertEqual(msg.apns.payload.aps.sound, "default")
            self.assertTrue(msg.apns.payload.aps.content_available)

    def test_non_ring_event_attaches_android_notification_channel_and_apns(self) -> None:
        sent_multicast: list[_DummyObj] = []

        fake_messaging = types.SimpleNamespace(
            AndroidConfig=lambda **kw: _DummyObj(**kw),
            AndroidNotification=lambda **kw: _DummyObj(**kw),
            APNSConfig=lambda **kw: _DummyObj(**kw),
            APNSPayload=lambda **kw: _DummyObj(**kw),
            Aps=lambda **kw: _DummyObj(**kw),
            ApsAlert=lambda **kw: _DummyObj(**kw),
            Notification=lambda **kw: _DummyObj(**kw),
            MulticastMessage=lambda **kw: _DummyObj(**kw),
            Message=lambda **kw: _DummyObj(**kw),
            send_each_for_multicast=lambda msg: (
                sent_multicast.append(msg)
                or types.SimpleNamespace(success_count=1, failure_count=0, responses=[])
            ),
            send=lambda msg: None,
        )
        fake_firebase_admin = types.SimpleNamespace(messaging=fake_messaging)

        fcm_push._firebase_initialized = True
        fcm_push._firebase_available = True

        with patch.dict(
            sys.modules,
            {
                "firebase_admin": fake_firebase_admin,
                "firebase_admin.messaging": fake_messaging,
            },
        ):
            fcm_push._send_topic_or_tokens(
                title="RUVO Order #99",
                body="Kitchen & rider accepted Order #99!",
                topic="ruvo_customer_5",
                tokens=["customer-token-1"],
                data={"type": "order_status", "order_id": "99", "status": "accepted"},
            )

        self.assertEqual(len(sent_multicast), 1)
        msg = sent_multicast[0]
        self.assertEqual(msg.android.priority, "high")
        self.assertEqual(msg.android.notification.channel_id, "ruvo_orders_high")
        self.assertEqual(msg.notification.title, "RUVO Order #99")
        self.assertEqual(msg.apns.payload.aps.sound, "default")


if __name__ == "__main__":
    unittest.main()
