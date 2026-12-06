"""Standards-based browser push shared by RUVO Order and Rider."""

import base64
import hmac
import json
import logging
import os
import re
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from threading import BoundedSemaphore
from urllib.parse import urlsplit

from app.config import settings

PREFIX = "webpush:"
logger = logging.getLogger(__name__)
_pool = ThreadPoolExecutor(max_workers=4, thread_name_prefix="ruvo-web-push")
_slots = BoundedSemaphore(64)
_P256_ORDER = 0xFFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551


def parse_subscription(token: str) -> dict:
    if not token.startswith(PREFIX) or len(token) > 512:
        raise ValueError("Invalid push subscription")
    try:
        info = json.loads(token[len(PREFIX):])
        endpoint = info["endpoint"]
        keys = info["keys"]
        url = urlsplit(endpoint)
        host = url.hostname or ""
        apple = bool(re.fullmatch(r"[a-z0-9-]+(?:\.[a-z0-9-]+)*\.push\.apple\.com", host))
        google = host == "fcm.googleapis.com" and (
            url.path.startswith("/fcm/send/") or url.path.startswith("/wp/")
        )
        mozilla = host == "updates.push.services.mozilla.com" and url.path.startswith("/wpush/")
        if (url.scheme != "https" or url.netloc != host or not url.path.startswith("/")
                or url.path == "/" or url.fragment or not (apple or google or mozilla)
                or not re.fullmatch(r"B[A-Za-z0-9_-]{86}", keys["p256dh"])
                or not re.fullmatch(r"[A-Za-z0-9_-]{22}", keys["auth"])):
            raise ValueError("Invalid push subscription")
        return {"endpoint": endpoint, "keys": {"p256dh": keys["p256dh"], "auth": keys["auth"]}}
    except (AttributeError, KeyError, TypeError, ValueError) as exc:
        raise ValueError("Invalid push subscription") from exc


@lru_cache(maxsize=1)
def _vapid_key():
    from cryptography.hazmat.primitives.asymmetric import ec
    # Derive a separate stable key from the deployment secret. Rotating the
    # JWT secret also rotates this key and requires subscriptions to renew.
    digest = hmac.digest(settings.jwt_secret.encode(), b"RUVO Web Push VAPID v1", "sha256")
    return ec.derive_private_key(int.from_bytes(digest, "big") % (_P256_ORDER - 1) + 1, ec.SECP256R1())


def public_key() -> str:
    from cryptography.hazmat.primitives import serialization
    key = _vapid_key().public_key().public_bytes(
        serialization.Encoding.X962, serialization.PublicFormat.UncompressedPoint,
    )
    return base64.urlsafe_b64encode(key).rstrip(b"=").decode()


def _send(token: str, payload: str) -> None:
    try:
        from cryptography.hazmat.primitives import serialization
        from pywebpush import webpush
        from requests import Session

        class PushSession(Session):
            def post(self, url, **kwargs):
                return super().post(url, allow_redirects=False, **kwargs)

        key = _vapid_key().private_bytes(
            serialization.Encoding.DER, serialization.PrivateFormat.TraditionalOpenSSL,
            serialization.NoEncryption(),
        )
        with PushSession() as session:
            webpush(
                parse_subscription(token), data=payload,
                vapid_private_key=base64.urlsafe_b64encode(key).decode(),
                vapid_claims={
                    "sub": os.getenv(
                        "RUVO_WEB_PUSH_SUBJECT",
                        settings.web_app_origin or "https://ruvo-staging.de.deplexo.com",
                    )
                },
                ttl=120, timeout=3, headers={"Urgency": "high"}, requests_session=session,
            )
    except Exception as exc:
        response = getattr(exc, "response", None)
        status = response.status_code if response is not None else None
        if status in (404, 410):
            try:
                from sqlalchemy import delete
                from app.database import SessionLocal
                from app.models.device_token import DevicePushToken

                with SessionLocal() as db:
                    db.execute(delete(DevicePushToken).where(DevicePushToken.token == token))
                    db.commit()
            except Exception:
                pass
        logger.warning("RUVO Web Push failed (%s, HTTP %s)", type(exc).__name__, status)


def queue_notifications(
    tokens: list[str],
    data: dict[str, str],
    *,
    title: str | None = None,
    body: str | None = None,
) -> None:
    rider = data.get("type") == "new_order"
    payload = json.dumps({
        "title": title or ("RUVO Rider" if rider else "RUVO Order"),
        "body": body or ("A new order is ready to review." if rider else "Your order has an update."),
        "path": "/app/rider/" if rider else "/app/order/",
    })
    for token in tokens:
        if not _slots.acquire(blocking=False):
            logger.warning("RUVO Web Push queue is full")
            break
        try:
            future = _pool.submit(_send, token, payload)
        except RuntimeError:
            _slots.release()
            break
        future.add_done_callback(lambda _: _slots.release())
