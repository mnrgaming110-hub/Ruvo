"""Real-time online food photo search with bounded in-memory caching.

Tier 2 photo resolver for dishes not matched in the existing RUVO DB catalog:
1. Optional Pexels API (when PEXELS_API_KEY is configured) -> images.pexels.com
2. Free zero-key Wikimedia Commons API -> upload.wikimedia.org (500px thumbnails)

Filters out non-food files (SVGs, logos, maps, flags, diagrams, tiny icons) and
runs deduplicated parallel lookups so multi-item menu scans stay fast (< 3s).
"""

from __future__ import annotations

import base64
from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
import logging
import re

import httpx

from app.config import settings
from app.services.menu_importer import is_unreliable_photo_url

logger = logging.getLogger("ruvo.photo_search")

_USER_AGENT = "RUVO-FoodDelivery/1.0 (https://ruvo-3fb3b.web.app)"
_ALLOWED_MIMES = {"image/jpeg", "image/webp", "image/png"}
_BAD_TITLE_RE = re.compile(
    r"(?i)(?:^|[\s_\-/])(logo|icon|map|flag|coat|diagram|chart|sign|poster|menu|flyer|restaurant|shop|store|shack|brand|building|street|person|people|man|woman|girl|boy|child|portrait|chef|kitchen|market|stall|wiki|seal|emblem|stamp|18\d\d|19\d\d)(?:$|[\s_\-/.])"
)


def _clean_query(query: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9\s]", " ", query or "").strip().lower()
    return re.sub(r"\s+", " ", cleaned)[:80]


def _search_pixabay(query: str, api_key: str) -> str:
    """Fetch a real food photo from Pixabay API (category=food, image_type=photo)."""
    try:
        resp = httpx.get(
            "https://pixabay.com/api/",
            params={
                "key": api_key,
                "q": query,
                "image_type": "photo",
                "category": "food",
                "orientation": "horizontal",
                "safesearch": "true",
                "per_page": 5,
            },
            headers={"User-Agent": _USER_AGENT},
            timeout=4.0,
        )
        resp.raise_for_status()
        hits = resp.json().get("hits") or []
        for hit in hits:
            # Prefer small previewURL/webformatURL and inline as permanent data URI
            # because Pixabay hotlink URLs expire after 24 hours by policy.
            url = str(hit.get("webformatURL") or hit.get("previewURL") or "")
            if not url.startswith(("https://pixabay.com/", "https://cdn.pixabay.com/")):
                continue
            try:
                img_resp = httpx.get(url, headers={"User-Agent": _USER_AGENT}, timeout=4.0)
                if img_resp.status_code == 200:
                    ct = (img_resp.headers.get("content-type") or "").split(";", 1)[0].strip().lower()
                    body = img_resp.content
                    if ct in _ALLOWED_MIMES and 1000 <= len(body) <= 180_000:
                        return f"data:{ct};base64,{base64.b64encode(body).decode('ascii')}"
            except Exception:
                continue
    except Exception as exc:
        logger.debug("Pixabay photo search failed for %r: %s", query, type(exc).__name__)
    return ""


def _search_pexels(query: str, api_key: str) -> str:
    try:
        resp = httpx.get(
            "https://api.pexels.com/v1/search",
            params={"query": f"{query} food dish", "per_page": 3, "orientation": "landscape"},
            headers={"Authorization": api_key, "User-Agent": _USER_AGENT},
            timeout=3.5,
        )
        resp.raise_for_status()
        photos = resp.json().get("photos") or []
        for photo in photos:
            src = photo.get("src") or {}
            url = src.get("medium") or src.get("large") or ""
            if isinstance(url, str) and url.startswith("https://images.pexels.com/"):
                return url
    except Exception as exc:
        logger.debug("Pexels photo search failed for %r: %s", query, type(exc).__name__)
    return ""


def _strip_query_params(url: str) -> str:
    return url.split("?", 1)[0]


def _search_wikipedia_pageimage(query: str) -> str:
    """Fetch the curated main article image from English Wikipedia (fast, high precision)."""
    # Drop country modifiers like 'sri lankan' so Wikipedia hits the dish article (e.g. 'Puttu', not 'Sri Lanka')
    dish_only = re.sub(r"\b(sri|lanka|lankan|indian|tamil|sinhala|special|style|hotel)\b", "", query).strip()
    search_term = re.sub(r"\s+", " ", dish_only) or query
    tokens = {t for t in search_term.split() if len(t) >= 3}
    try:
        resp = httpx.get(
            "https://en.wikipedia.org/w/api.php",
            params={
                "action": "query",
                "format": "json",
                "generator": "search",
                "gsrsearch": search_term,
                "gsrlimit": 5,
                "prop": "pageimages",
                "pithumbsize": 500,
                "piprop": "thumbnail",
            },
            headers={"User-Agent": _USER_AGENT},
            timeout=4.5,
        )
        resp.raise_for_status()
        pages = (resp.json().get("query") or {}).get("pages") or {}
    except Exception as exc:
        logger.debug("Wikipedia pageimage search failed for %r: %s", query, type(exc).__name__)
        return ""

    ordered = sorted(pages.values(), key=lambda p: int(p.get("index") or 999))
    for page in ordered:
        title = str(page.get("title") or "")
        if _BAD_TITLE_RE.search(title):
            continue
        thumb = page.get("thumbnail") or {}
        url = _strip_query_params(str(thumb.get("source") or ""))
        lower_url = url.lower()
        if _BAD_TITLE_RE.search(url):
            continue
        # Require at least one dish token in page title or image filename
        combined = f"{title.lower()} {lower_url}"
        if tokens and not any(t in combined for t in tokens):
            continue
        width = int(thumb.get("width") or 0)
        height = int(thumb.get("height") or 0)
        if (
            url.startswith("https://upload.wikimedia.org/")
            and not is_unreliable_photo_url(url)
            and lower_url.endswith((".jpg", ".jpeg", ".webp"))
            and width >= 240
            and height >= 160
        ):
            return url
    return ""


def _search_wikimedia(query: str) -> str:
    tokens = {t for t in query.split() if len(t) >= 3}
    try:
        resp = httpx.get(
            "https://commons.wikimedia.org/w/api.php",
            params={
                "action": "query",
                "format": "json",
                "generator": "search",
                "gsrnamespace": 6,
                "gsrsearch": query,
                "gsrlimit": 6,
                "prop": "imageinfo",
                "iiprop": "url|mime|size",
                "iiurlwidth": 500,
            },
            headers={"User-Agent": _USER_AGENT},
            timeout=4.5,
        )
        resp.raise_for_status()
        pages = (resp.json().get("query") or {}).get("pages") or {}
    except Exception as exc:
        logger.debug("Wikimedia photo search failed for %r: %s", query, type(exc).__name__)
        return ""

    best_url = ""
    best_score = -1
    for page in pages.values():
        title = str(page.get("title") or "")
        if _BAD_TITLE_RE.search(title):
            continue
        infos = page.get("imageinfo") or []
        if not infos:
            continue
        info = infos[0]
        mime = str(info.get("mime") or "").lower()
        if mime not in _ALLOWED_MIMES:
            continue
        width = int(info.get("width") or 0)
        height = int(info.get("height") or 0)
        if width < 300 or height < 200:
            continue
        url = _strip_query_params(str(info.get("thumburl") or info.get("url") or ""))
        if not url.startswith("https://upload.wikimedia.org/") or is_unreliable_photo_url(url):
            continue
        lower_title = title.lower()
        score = sum(20 for tok in tokens if tok in lower_title)
        if mime == "image/jpeg":
            score += 10
        if 0.7 <= (width / max(height, 1)) <= 1.8:
            score += 8
        if score > best_score:
            best_score = score
            best_url = url
    return best_url


@lru_cache(maxsize=512)
def search_food_photo_online(query: str) -> str:
    """Return a real food photo URL for an arbitrary dish query, or '' if unavailable."""
    cleaned = _clean_query(query)
    if len(cleaned) < 2:
        return ""
    pixabay_key = settings.pixabay_api_key.get_secret_value().strip()
    if pixabay_key:
        url = _search_pixabay(cleaned, pixabay_key)
        if url:
            return url
    pexels_key = settings.pexels_api_key.get_secret_value().strip()
    if pexels_key:
        url = _search_pexels(cleaned, pexels_key)
        if url:
            return url
    url = _search_wikipedia_pageimage(cleaned)
    if url:
        return url
    return _search_wikimedia(cleaned)


def fill_missing_photos_online(items: list[dict], *, max_unique_queries: int = 16) -> None:
    """Resolve missing dish photos in parallel (mutates items in place)."""
    pending_queries: list[str] = []
    seen: set[str] = set()
    for item in items:
        if item.get("photo"):
            continue
        q = _clean_query(str(item.get("photo_query") or item.get("dish") or ""))
        if len(q) >= 2 and q not in seen:
            seen.add(q)
            pending_queries.append(q)
            if len(pending_queries) >= max_unique_queries:
                break
    if not pending_queries:
        return
    resolved: dict[str, str] = {}
    with ThreadPoolExecutor(max_workers=min(2, len(pending_queries))) as pool:
        futures = {pool.submit(search_food_photo_online, q): q for q in pending_queries}
        for fut, q in futures.items():
            try:
                url = fut.result(timeout=8.0)
                if url:
                    resolved[q] = url
            except Exception:
                pass
    for item in items:
        if not item.get("photo"):
            q = _clean_query(str(item.get("photo_query") or item.get("dish") or ""))
            if q in resolved:
                item["photo"] = resolved[q]
