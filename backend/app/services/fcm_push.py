import base64
import json
import logging
import os
import threading
from typing import Iterable

from app.services.web_push import PREFIX, queue_notifications

logger = logging.getLogger(__name__)

_firebase_lock = threading.Lock()
_firebase_initialized = False
_firebase_available = False


def _prune_dead_tokens(dead_tokens: list[str]) -> None:
    if not dead_tokens:
        return
    try:
        from sqlalchemy import delete
        from app.database import SessionLocal
        from app.models.device_token import DevicePushToken

        with SessionLocal() as db:
            db.execute(delete(DevicePushToken).where(DevicePushToken.token.in_(dead_tokens)))
            db.commit()
    except Exception as exc:
        logger.debug("Dead FCM token prune skipped: %s", type(exc).__name__)


def firebase_push_ready() -> bool:
    global _firebase_initialized, _firebase_available
    if _firebase_initialized and _firebase_available:
        return True
    with _firebase_lock:
        if _firebase_initialized:
            return _firebase_available
        raw_json = (
            os.environ.get("FIREBASE_SERVICE_ACCOUNT_JSON")
            or os.environ.get("FIREBASE_SERVICE_ACCOUNT_JS")
            or ""
        ).strip()
        cred_path = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "").strip()
        if not raw_json and not cred_path:
            _firebase_initialized = True
            _firebase_available = False
            return False
        try:
            import firebase_admin
            from firebase_admin import credentials

            if not firebase_admin._apps:
                if raw_json:
                    if raw_json.startswith("base64:"):
                        raw_json = base64.b64decode(raw_json[7:], validate=True).decode("utf-8")
                    service_account = json.loads(raw_json)
                    if not isinstance(service_account, dict):
                        raise ValueError("Expected a Firebase service-account JSON object")
                    cred = credentials.Certificate(service_account)
                else:
                    cred = credentials.Certificate(cred_path)
                firebase_admin.initialize_app(cred)
            _firebase_initialized = True
            _firebase_available = True
        except Exception as exc:
            logger.warning(
                "Firebase Admin unavailable (%s). Check the Firebase service-account credential.",
                type(exc).__name__,
            )
            # Only permanently cache config/JSON errors; allow retry on transient failures
            if isinstance(exc, (ValueError, json.JSONDecodeError, FileNotFoundError)):
                _firebase_initialized = True
            _firebase_available = False
        return _firebase_available


def _send_topic_or_tokens(
    *,
    title: str,
    body: str,
    topic: str | None = None,
    tokens: Iterable[str] = (),
    data: dict[str, str] | None = None,
) -> None:
    token_list = [token for token in dict.fromkeys(tokens) if token]
    web_tokens = [token for token in token_list if token.startswith(PREFIX)]
    if web_tokens:
        queue_notifications(web_tokens, data or {}, title=title, body=body)
    token_list = [token for token in token_list if not token.startswith(PREFIX)]
    if not firebase_push_ready():
        return
    try:
        from firebase_admin import messaging

        payload = {k: str(v) for k, v in (data or {}).items()}
        payload.setdefault("title", title)
        payload.setdefault("body", body)

        # Ring-worthy alerts MUST be Android high-priority data-only so Android ALWAYS wakes
        # RuvoFirebaseMessagingService on lock screen, background, and killed app states,
        # while iOS still receives a full native APNs alert banner + sound.
        msg_type = payload.get("type", "")
        msg_status = payload.get("status", "")
        is_ring_event = msg_type == "new_order" or (
            msg_type == "order_status" and msg_status in {"picked_up", "delivered"}
        )

        if is_ring_event:
            android_cfg = messaging.AndroidConfig(priority="high")
            apns_cfg = messaging.APNSConfig(
                headers={
                    "apns-priority": "10",
                    "apns-push-type": "alert",
                },
                payload=messaging.APNSPayload(
                    aps=messaging.Aps(
                        alert=messaging.ApsAlert(title=title, body=body),
                        sound="default",
                        content_available=True,
                    ),
                ),
            )
            notification = None
        else:
            android_cfg = messaging.AndroidConfig(
                priority="high",
                notification=messaging.AndroidNotification(
                    channel_id="ruvo_orders_high",
                    sound="default",
                ),
            )
            apns_cfg = messaging.APNSConfig(
                headers={
                    "apns-priority": "10",
                    "apns-push-type": "alert",
                },
                payload=messaging.APNSPayload(
                    aps=messaging.Aps(
                        sound="default",
                        content_available=True,
                    ),
                ),
            )
            notification = messaging.Notification(title=title, body=body)
        sent_to_tokens = False
        if token_list:
            # Chunk into batches of 500 (Firebase Admin SDK hard limit)
            for i in range(0, len(token_list), 500):
                batch = token_list[i : i + 500]
                try:
                    result = messaging.send_each_for_multicast(
                        messaging.MulticastMessage(
                            tokens=batch,
                            notification=notification,
                            android=android_cfg,
                            apns=apns_cfg,
                            data=payload,
                        )
                    )
                    sent_to_tokens = sent_to_tokens or result.success_count > 0
                    if result.failure_count:
                        dead: list[str] = []
                        failures = set()
                        for tok, response in zip(batch, result.responses):
                            if not response.success and response.exception is not None:
                                exc_name = type(response.exception).__name__
                                failures.add(exc_name)
                                if exc_name in ("UnregisteredError", "SenderIdMismatchError"):
                                    dead.append(tok)
                        if dead:
                            _prune_dead_tokens(dead)
                        logger.warning(
                            "FCM event=%s order=%s accepted=%d rejected=%d errors=%s",
                            payload.get("type"), payload.get("order_id"),
                            result.success_count, result.failure_count, ",".join(sorted(failures)),
                        )
                except Exception as exc:
                    logger.warning("FCM multicast batch failed: %s", type(exc).__name__)
        # Send to topic only when no direct device tokens succeeded (prevents duplicate pushes)
        if topic and not sent_to_tokens:
            try:
                messaging.send(
                    messaging.Message(
                        topic=topic,
                        notification=notification,
                        android=android_cfg,
                        apns=apns_cfg,
                        data=payload,
                    )
                )
            except Exception as exc:
                logger.warning("FCM topic send failed: %s", type(exc).__name__)
    except Exception as exc:
        logger.warning("FCM push send failed: %s", exc)


def notify_new_order(
    *,
    order_id: int,
    driver_id: int | None,
    total: int,
    summary: str,
    driver_tokens: Iterable[str] = (),
) -> None:
    topic = f"ruvo_driver_{driver_id}" if driver_id else "ruvo_all_riders"
    _send_topic_or_tokens(
        title=f"New RUVO Order #{order_id}",
        body=f"{summary} · Rs. {total}" if summary else f"New order total Rs. {total}",
        topic=topic,
        tokens=driver_tokens,
        data={"type": "new_order", "order_id": str(order_id)},
    )


def notify_order_status(
    *,
    order_id: int,
    customer_id: int,
    status: str,
    customer_tokens: Iterable[str] = (),
) -> None:
    messages = {
        "accepted": f"Kitchen & rider accepted Order #{order_id}!",
        "ready": f"Order #{order_id} is ready for pickup!",
        "picked_up": f"Your rider picked up Order #{order_id} — on the way!",
        "delivered": f"Order #{order_id} has been delivered. Enjoy!",
        "cancelled": f"Order #{order_id} was cancelled.",
    }
    body = messages.get(status)
    if not body:
        return
    _send_topic_or_tokens(
        title=f"RUVO Order #{order_id}",
        body=body,
        topic=f"ruvo_customer_{customer_id}",
        tokens=customer_tokens,
        data={"type": "order_status", "order_id": str(order_id), "status": status},
    )


def notify_order_issue(
    *,
    order_id: int,
    customer_id: int,
    title: str,
    body: str,
    status: str,
    customer_tokens: Iterable[str] = (),
) -> None:
    _send_topic_or_tokens(
        title=title,
        body=body,
        topic=f"ruvo_customer_{customer_id}",
        tokens=customer_tokens,
        data={"type": "order_issue", "order_id": str(order_id), "status": status},
    )
