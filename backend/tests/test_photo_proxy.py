import asyncio
import unittest
from unittest.mock import patch

from fastapi import HTTPException

from app.api.food import proxy_food_photo


class _FakeStreamResp:
    def __init__(self, status_code: int, headers: dict[str, str], body: bytes):
        self.status_code = status_code
        self.headers = headers
        self._body = body

    async def __aenter__(self):
        return self

    async def __aexit__(self, exc_type, exc, tb):
        return False

    async def aiter_bytes(self, chunk_size: int = 32768):
        if self._body:
            yield self._body


class _FakeAsyncClient:
    def __init__(self, resp: _FakeStreamResp):
        self._resp = resp
        self.is_closed = False

    def stream(self, method: str, url: str, headers=None):
        return self._resp


class PhotoProxyTests(unittest.TestCase):
    def test_rejects_untrusted_and_non_https_urls(self) -> None:
        for bad in (
            "http://upload.wikimedia.org/a.jpg",
            "https://127.0.0.1/secret.png",
            "https://localhost/admin",
            "https://evil.example.com/photo.jpg",
            "https://user:pass@upload.wikimedia.org/a.jpg",
        ):
            with self.assertRaises(HTTPException) as ctx:
                asyncio.run(proxy_food_photo(url=bad))
            self.assertEqual(ctx.exception.status_code, 400)

    def test_proxies_trusted_image_with_cors_and_cache_headers(self) -> None:
        fake_resp = _FakeStreamResp(
            200,
            {"content-type": "image/jpeg; charset=binary"},
            b"\xff\xd8\xff\xe0test-jpeg",
        )
        with patch("app.api.food._get_photo_proxy_client", return_value=_FakeAsyncClient(fake_resp)):
            res = asyncio.run(proxy_food_photo(url="https://cdn.pixabay.com/photo/dish.jpg"))

        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.media_type, "image/jpeg")
        self.assertEqual(res.headers.get("access-control-allow-origin"), "*")
        self.assertEqual(res.headers.get("x-content-type-options"), "nosniff")
        self.assertIn("max-age=86400", res.headers.get("cache-control", ""))

    def test_rejects_non_image_content_type(self) -> None:
        fake_resp = _FakeStreamResp(
            200,
            {"content-type": "text/html"},
            b"<html>nope</html>",
        )
        with patch("app.api.food._get_photo_proxy_client", return_value=_FakeAsyncClient(fake_resp)):
            with self.assertRaises(HTTPException) as ctx:
                asyncio.run(proxy_food_photo(url="https://cdn.pixabay.com/photo/not-an-image"))
        self.assertEqual(ctx.exception.status_code, 415)


if __name__ == "__main__":
    unittest.main()
