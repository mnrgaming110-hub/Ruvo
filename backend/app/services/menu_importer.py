"""Smart multi-language menu text parser, auto-categorizer, and exact dish photo matcher.

Supports pasted menus in English, Sinhala, Tamil, Singlish, WhatsApp bullet lists,
and multi-portion lines (e.g., "Chicken Kottu Normal 850 / Full 1100").
"""

from __future__ import annotations

import re
from typing import Iterable


# Sinhala / Tamil / Singlish -> normalized English keywords for categorization & photo matching
_TRANSLATION_HINTS: list[tuple[str, str]] = [
    # Sinhala
    ("චිකන්", "chicken"),
    ("කුකුල්", "chicken"),
    ("බීෆ්", "beef"),
    ("හරක්", "beef"),
    ("බිත්තර", "egg"),
    ("මාළු", "fish"),
    ("ඉස්සෝ", "prawns"),
    ("මික්ස්", "mixed"),
    ("චීස්", "cheese"),
    ("එළවළු", "vegetable"),
    ("කොත්තු", "kotthu"),
    ("ඩොල්ෆින්", "dolphin"),
    ("ඉඳිආප්ප", "string hopper"),
    ("ඉදිආප්ප", "string hopper"),
    ("ආප්ප", "hoppers"),
    ("පරාටා", "parotta"),
    ("රොටී", "rotti"),
    ("පිට්ටු", "pittu"),
    ("නූඩ්ල්ස්", "noodles"),
    ("ෆ්‍රයිඩ් රයිස්", "fried rice"),
    ("බත්", "rice"),
    ("බිරියානි", "biriyani"),
    ("ඩෙවල්", "devilled"),
    ("කරි", "curry"),
    ("බර්ගර්", "burger"),
    ("රෝල්ස්", "rolls"),
    ("සමෝසා", "samosa"),
    ("තේ", "tea"),
    ("කෝපි", "coffee"),
    ("ජූස්", "juice"),
    ("ෆුල්", "Full"),
    ("නෝමල්", "Normal"),
    ("හාෆ්", "Half"),
    # Tamil
    ("சிக்கன்", "chicken"),
    ("கோழி", "chicken"),
    ("பீப்", "beef"),
    ("மாட்டிறைச்சி", "beef"),
    ("மட்டன்", "mutton"),
    ("முட்டை", "egg"),
    ("மீன்", "fish"),
    ("இறால்", "prawns"),
    ("மிக்ஸ்", "mixed"),
    ("சீஸ்", "cheese"),
    ("காய்கறி", "vegetable"),
    ("கொத்து", "kotthu"),
    ("இடியாப்பம்", "string hopper"),
    ("ஆப்பம்", "hoppers"),
    ("பரோட்டா", "parotta"),
    ("ரொட்டி", "rotti"),
    ("புட்டு", "pittu"),
    ("நூடுல்ஸ்", "noodles"),
    ("பிரைட் ரைஸ்", "fried rice"),
    ("பிரியாணி", "biriyani"),
    ("சோறு", "rice"),
    ("கறி", "curry"),
    ("பர்கர்", "burger"),
    ("டீ", "tea"),
    ("ஜூஸ்", "juice"),
    # Singlish spelling variants
    ("koththu", "kotthu"),
    ("kottu", "kotthu"),
    ("parata", "parotta"),
    ("paratha", "parotta"),
    ("paratta", "parotta"),
    ("porotta", "parotta"),
    ("barotta", "parotta"),
    ("deviled", "devilled"),
    ("roti", "rotti"),
    ("idiappa", "string hopper"),
    ("indiyappa", "string hopper"),
    ("appa", "hoppers"),
    ("biryani", "biriyani"),
    ("buriyani", "biriyani"),
    ("nasi", "fried rice"),
]

# Ordered category rules: (category_name, keywords_any)
_CATEGORY_RULES: list[tuple[str, tuple[str, ...]]] = [
    ("String Hopper Kottu", ("string hopper kotthu", "stringhopper kotthu", "idiappa kotthu")),
    ("Dolphin Kottu", ("dolphin",)),
    ("Kottu", ("kotthu",)),
    ("Biryani", ("biriyani", "sawans", "sawan")),
    ("Fried Rice", ("fried rice", "nasi goreng", "mongolian rice", "chopsuey rice")),
    ("Combos & Packs", ("bundy", "pack", "combo", "meal box")),
    ("Parotta & Curry", ("parotta", "veecha", "godamba")),
    ("String Hoppers", ("string hopper", "string hoppers", "stringhopper", "stringhoppers")),
    ("Hoppers", ("hopper", "hoppers")),
    ("Pittu, Rotti & Noodles", ("pittu", "rotti", "noodles", "pasta", "macaroni", "spaghetti")),
    ("Curries", ("curry", "curries", "devilled", "deviled", "chicken parts", "babath", "stew", "gravy", "masala", "ambul", "pol sambol", "sambol")),
    ("Burgers & Fast Food", ("burger", "burgers", "submarine", "sandwich", "sandwiches", "shawarma", "wrap", "wraps", "pizza", "fries", "hotdog")),
    ("Short Eats", ("roll", "rolls", "samosa", "samosas", "cutlet", "cutlets", "patty", "patties", "wade", "vadai", "bun", "buns", "pastry")),
    ("Drinks & Desserts", ("juice", "tea", "coffee", "faluda", "milkshake", "shake", "milo", "iced", "nescafe", "lime", "lassi", "soda", "coke", "water", "watalappan", "pudding", "ice cream", "mojito")),
]

# Known flaky/cloud-blocking/broken URL patterns that must never be picked as photos
UNRELIABLE_PHOTO_HOSTS = frozenset({"www.islandsmile.org", "islandsmile.org"})

# Curated fallback trusted HTTPS dish photos (100% live-verified HTTP 200 image/*; all in PREVIEW_PHOTO_HOSTS)
_FALLBACK_PHOTOS: list[tuple[tuple[str, ...], str]] = [
    (("beef", "kotthu"), "https://www.pastimahiyangana.lk/images/menu/kottu/beef-kottu.webp"),
    (("chicken", "kotthu"), "https://www.pastimahiyangana.lk/images/menu/kottu/chicken-kottu.webp"),
    (("egg", "kotthu"), "https://ordernow.lk/uploads/327_1711202977egg-kottu.jpg"),
    (("string hopper", "kotthu"), "https://d2ncjxd2rk2vpl.cloudfront.net/rasaimachan/product/61558c5bdf553600064e2ce1/600x600/95/outside/0271dd76-4d2c-4b69-b50f-310294c9606c"),
    (("dolphin",), "https://api.bigplate.lk/storage/food-items/01KKA236DFDTZ4CBRMDBZBGGPY.png"),
    (("kotthu",), "https://www.pastimahiyangana.lk/images/menu/kottu/chicken-kottu.webp"),
    (("parotta",), "https://d1w7312wesee68.cloudfront.net/Zdn8a0d8N5ACfjdFraxcN4gGJo0ULOz5PORrZl92-to/resize%3Afit%3A720%3A720/plain/s3%3A/toasttab/restaurants/restaurant-59682000000000000/menu/items/5/item-100000005827579305_1609130020.jpg"),
    (("fried rice",), "https://www.chinesedragoncafe.com/cdn/shop/files/chicken-rice_533x.jpg?v=1727954733"),
    (("biriyani",), "https://www.chinesedragoncafe.com/cdn/shop/files/chicken-rice_533x.jpg?v=1727954733"),
    (("hopper",), "https://bmkltsly13vb.compat.objectstorage.ap-singapore-1.oraclecloud.com/cdn.sg.life.lk/media/images/image_1a638f5676.jpg"),
    (("noodle",), "https://topsrilankanrecipe.com/wp-content/uploads/2018/04/17a-400x400.jpg"),
    (("rotti",), "https://exploresrilanka.lk/wp-content/uploads/2023/12/Screenshot-2023-12-11-at-17.53.43.png"),
    (("pittu",), "https://d1wvfb9o4f1cvo.cloudfront.net/2021/06/Coconut-Pittu.jpg"),
    (("samosa",), "https://exploresrilanka.lk/wp-content/uploads/2023/12/Screenshot-2023-12-11-at-17.53.43.png"),
    (("rolls",), "https://exploresrilanka.lk/wp-content/uploads/2023/12/Screenshot-2023-12-11-at-17.53.43.png"),
    (("prawn",), "https://www.pastimahiyangana.lk/images/menu/bytes/devilled-prawns.webp"),
    (("deviled",), "https://www.pastimahiyangana.lk/images/menu/bytes/devilled-prawns.webp"),
    (("curry",), "https://cdn.myportfolio.com/fb82885b-43aa-4781-985d-5c09e1993293/ae77f2fb-1ea3-4da7-bf86-bbd4f3b43fbf_rw_1200.jpg?h=2d65304b47af519810d6dced5e31d54b"),
]

_PORTION_LABELS = {
    "s": "Small",
    "sm": "Small",
    "small": "Small",
    "r": "Regular",
    "reg": "Regular",
    "regular": "Regular",
    "n": "Normal",
    "norm": "Normal",
    "normal": "Normal",
    "m": "Medium",
    "med": "Medium",
    "medium": "Medium",
    "h": "Half",
    "half": "Half",
    "f": "Full",
    "full": "Full",
    "l": "Large",
    "lg": "Large",
    "large": "Large",
    "xl": "XL",
    "family": "Family",
    "per person": "Per person",
    "single": "Single serving",
}


def normalize_for_matching(text: str) -> str:
    lowered = text.lower()
    for src, dst in _TRANSLATION_HINTS:
        if src.isascii():
            lowered = re.sub(rf"\b{re.escape(src)}\b", f" {dst} ", lowered)
        elif src in lowered:
            lowered = lowered.replace(src, f" {dst} ")
    return " ".join(re.findall(r"[a-z0-9]+", lowered))


def _has_keyword(norm_text: str, keyword: str) -> bool:
    return bool(re.search(rf"\b{re.escape(keyword)}\b", norm_text))


_CATEGORY_SPELLING_MAP: dict[str, str] = {
    "kotthu": "Kottu",
    "koththu": "Kottu",
    "kothu": "Kottu",
    "dolphin kotthu": "Dolphin Kottu",
    "dolphin koththu": "Dolphin Kottu",
    "string hopper kotthu": "String Hopper Kottu",
    "biriyani": "Biryani",
    "buriyani": "Biryani",
    "parotta and curry": "Parotta & Curry",
    "string hoppers and curry": "String Hoppers",
    "pittu, rotti and noodles": "Pittu, Rotti & Noodles",
    "bundy packs": "Combos & Packs",
}


def normalize_category_name(category: str) -> str:
    """Normalize spelling variants across old & future menus while preserving custom categories."""
    cleaned = re.sub(r"\s+", " ", (category or "").strip())
    if not cleaned:
        return "Other food"
    mapped = _CATEGORY_SPELLING_MAP.get(cleaned.lower())
    if mapped:
        return mapped
    cleaned = re.sub(r"(?i)\bkotht?hu\b", "Kottu", cleaned)
    return cleaned


def is_unreliable_photo_url(url: str) -> bool:
    low = (url or "").strip().lower()
    if any(host in low for host in UNRELIABLE_PHOTO_HOSTS):
        return True
    if "srilankanrolls.com/wp-content/" in low:
        return True
    if "upload.wikimedia.org/wikipedia/commons/thumb/" in low and "/640px-" in low:
        return True
    return False


def infer_category(dish_text: str, section_hint: str | None = None) -> str:
    norm_dish = normalize_for_matching(dish_text)
    for cat, keywords in _CATEGORY_RULES:
        if any(_has_keyword(norm_dish, k) for k in keywords):
            return cat
    if section_hint:
        norm_sec = normalize_for_matching(section_hint)
        for cat, keywords in _CATEGORY_RULES:
            if any(_has_keyword(norm_sec, k) for k in keywords):
                return cat
        cleaned_sec = re.sub(r"[^A-Za-z0-9\u0D80-\u0DFF\u0B80-\u0BFF &,'-]+", "", section_hint).strip()
        if 2 <= len(cleaned_sec) <= 36:
            return normalize_category_name(cleaned_sec)
    return "Other food"


_NOISE_TOKENS = {
    "bundy",
    "packs",
    "pack",
    "and",
    "single",
    "serving",
    "normal",
    "full",
    "half",
    "large",
    "small",
    "regular",
    "per",
    "person",
    "other",
    "food",
    "with",
    "special",
    "budget",
    "choice",
    "new",
    "hot",
    "fresh",
}

_TOKEN_SYNONYMS = {
    "hoppers": "hopper",
    "appa": "hopper",
    "aappa": "hopper",
    "paratta": "parotta",
    "paratha": "parotta",
    "barotta": "parotta",
    "porotta": "parotta",
    "kottu": "kotthu",
    "kothu": "kotthu",
    "roti": "rotti",
    "rotis": "rotti",
    "rottis": "rotti",
    "noodles": "noodle",
    "prawns": "prawn",
    "shrimp": "prawn",
    "curries": "curry",
    "devilled": "deviled",
    "vegetable": "veg",
    "veggie": "veg",
    "mix": "mixed",
    "biryani": "biriyani",
    "buriyani": "biriyani",
    "rolls": "roll",
    "samosas": "samosa",
    "cutlets": "cutlet",
    "patties": "patty",
    "burgers": "burger",
    "shawarmas": "shawarma",
    "submarines": "submarine",
    "sandwiches": "sandwich",
    "juices": "juice",
    "milkshakes": "milkshake",
    "shakes": "milkshake",
    "parts": "part",
    "eggs": "egg",
    "strings": "string",
}

_DISH_TYPES = {
    "kotthu",
    "dolphin",
    "string",
    "parotta",
    "hopper",
    "rice",
    "biriyani",
    "pittu",
    "rotti",
    "noodle",
    "pasta",
    "curry",
    "deviled",
    "babath",
    "roll",
    "samosa",
    "cutlet",
    "patty",
    "wade",
    "burger",
    "submarine",
    "sandwich",
    "shawarma",
    "pizza",
    "fries",
    "juice",
    "tea",
    "coffee",
    "faluda",
    "milkshake",
    "lassi",
    "watalappan",
    "pudding",
    "mojito",
}

_PROTEINS = {
    "chicken",
    "beef",
    "egg",
    "fish",
    "prawn",
    "squid",
    "mutton",
    "pork",
    "cheese",
    "veg",
    "mixed",
    "milk",
    "plain",
    "part",
}

_DISH_KEYWORDS = _DISH_TYPES | _PROTEINS | {"fried"}


def fallback_dish_photo(dish: str, category: str) -> str:
    """Return a curated static fallback photo URL if online search is unavailable."""
    clean_dish = re.sub(r"^\d{1,3}\s*[\.\)]\s*", "", dish).strip()
    dish_tokens = _canonical_tokens(clean_dish)
    cat_tokens = _canonical_tokens(category)
    norm_dish = " ".join(sorted(dish_tokens))
    norm_full = " ".join(sorted(dish_tokens | cat_tokens))
    for keywords, url in _FALLBACK_PHOTOS:
        canon_kw = [_TOKEN_SYNONYMS.get(k, k) for k in keywords]
        if all(k in norm_dish for k in canon_kw):
            return url
    for keywords, url in _FALLBACK_PHOTOS:
        canon_kw = [_TOKEN_SYNONYMS.get(k, k) for k in keywords]
        if all(k in norm_full for k in canon_kw):
            return url
    return ""


def _canonical_tokens(text: str) -> set[str]:
    out: set[str] = set()
    for t in normalize_for_matching(text).split():
        if t.isdigit() or t in _NOISE_TOKENS:
            continue
        out.add(_TOKEN_SYNONYMS.get(t, t))
    return out


# Minimal filler words safe to ignore when comparing exact price/offer identity.
# Product tiers ('budget', 'mini', 'family', 'jumbo', 'special', 'cheese', 'combo',
# 'double', 'extra') are NEVER ignored here so they cannot collide across tiers.
_OFFER_IDENTITY_STOPWORDS = {
    "and",
    "with",
    "the",
    "a",
    "of",
    "in",
    "for",
    "per",
    "person",
    "serving",
    "single",
    "regular",
    "normal",
    "full",
    "half",
    "small",
    "medium",
    "large",
    "other",
    "food",
}


def _offer_identity_tokens(text: str) -> frozenset[str]:
    out: set[str] = set()
    for t in normalize_for_matching(text).split():
        if t in _OFFER_IDENTITY_STOPWORDS:
            continue
        out.add(_TOKEN_SYNONYMS.get(t, t))
    return frozenset(out)


def canonical_offer_key(full_name: str) -> tuple[frozenset[str], str]:
    """Strict (dish_tokens, normalized_portion) key for matching offers to existing menu items.

    Preserves product tiers (budget, mini, family, jumbo, special, cheese, combo)
    so 'Chicken Kottu Normal' NEVER overwrites 'Budget Chicken Kottu'.
    """
    parts = [p.strip() for p in re.split(r"\s*(?:·|\||—)\s*", full_name) if p.strip()]
    portion = "regular"
    dish_part = full_name
    if len(parts) >= 3:
        dish_part = parts[1]
        portion = parts[-1].lower()
    elif len(parts) == 2:
        last_low = parts[-1].lower()
        if last_low in {"normal", "full", "half", "small", "medium", "large", "regular", "single serving", "combo"}:
            dish_part = parts[0]
            portion = last_low
        else:
            dish_part = parts[1]
    words = dish_part.split()
    if len(words) >= 2 and words[-1].lower() in {"normal", "full", "half", "small", "medium", "large"}:
        portion = words[-1].lower()
        dish_part = " ".join(words[:-1])
    if portion in {"single serving", "standard", "regular", "single"}:
        portion = "regular"
    dish_part = re.sub(r"^\d{1,3}\s*[\.\)]\s*", "", dish_part).strip()
    return _offer_identity_tokens(dish_part), portion


def detect_offer_header(text: str) -> tuple[bool, str]:
    """Detect whether pasted menu text represents a promotional offer or daily special."""
    head = "\n".join(text.splitlines()[:8]).lower()
    if re.search(r"\btoday'?s\s+offer\b", head):
        return True, "Today's Offer"
    if re.search(r"\bspecial\s+foods?\s+today\b|\btoday'?s\s+special\b", head):
        return True, "Special Today"
    if re.search(r"\b(flash\s+sale|mega\s+offer|special\s+offer|discount|promo|offer\s+price)\b", head):
        return True, "Special Offer"
    return False, ""


def _extract_dish_part(full_name: str) -> str:
    """Extract the clean dish name from 'Category · 12. Dish · Portion'."""
    parts = [p.strip() for p in full_name.split(" · ") if p.strip()]
    raw = parts[1] if len(parts) >= 2 else full_name
    return re.sub(r"^\d{1,3}\s*[\.\)]\s*", "", raw).strip()


def match_dish_photo(
    dish: str,
    category: str,
    db_photo_catalog: Iterable[tuple[str, str]] = (),
    *,
    allow_static_fallback: bool = True,
) -> str:
    """Return the best matching trusted photo URL from existing DB items or curated fallbacks.

    Enforces a strict DISH-TYPE guard so proteins alone (e.g. 'chicken') never
    cross-match different dish types (e.g. 'Chicken Rotti' never gets 'Chicken Curry').
    """
    clean_dish = re.sub(r"^\d{1,3}\s*[\.\)]\s*", "", dish).strip()
    db_photo_catalog = db_photo_catalog or ()
    dish_tokens = _canonical_tokens(clean_dish)
    cat_tokens = _canonical_tokens(category)
    bare_canon = {_TOKEN_SYNONYMS.get(b, b) for b in _BARE_MODIFIERS}
    # If dish is a bare modifier like "Chicken" under "Kotthu", include category as dish context
    effective_dish_tokens = (
        (dish_tokens | cat_tokens)
        if dish_tokens and dish_tokens <= bare_canon
        else dish_tokens
    )
    if not effective_dish_tokens:
        effective_dish_tokens = cat_tokens

    query_types = effective_dish_tokens & _DISH_TYPES
    query_proteins = effective_dish_tokens & _PROTEINS

    best_photo = ""
    best_score = 0

    for item_name, photo_url in db_photo_catalog:
        if not photo_url or is_unreliable_photo_url(photo_url):
            continue
        item_dish = _extract_dish_part(item_name)
        item_dish_tokens = _canonical_tokens(item_dish)
        item_all_tokens = _canonical_tokens(item_name)
        cand_types = item_dish_tokens & _DISH_TYPES
        cand_proteins = item_dish_tokens & _PROTEINS

        # HARD GUARD: never cross-match different dish types (e.g. Rotti vs Curry, Burger vs Kotthu)
        if query_types and cand_types and not (query_types & cand_types):
            continue
        # If query has a specific dish type not present in candidate at all, reject
        if query_types and not (query_types & item_all_tokens):
            continue

        dish_overlap = effective_dish_tokens & item_dish_tokens
        if not dish_overlap:
            continue
        score = len(dish_overlap) * 25
        # Reward dish type match strongly
        score += len(query_types & cand_types) * 40
        # Reward matching protein and penalize wrong protein
        score += len(query_proteins & cand_proteins) * 35
        score -= len(query_proteins - cand_proteins) * 28
        score -= len(cand_proteins - query_proteins) * 22
        # Exact dish token set match gets huge boost
        if effective_dish_tokens == item_dish_tokens:
            score += 90
        # Penalize extra mismatched dish types in candidate (e.g. String Hopper Kotthu vs String Hoppers)
        extra_types = cand_types - query_types
        score -= len(extra_types) * 45
        missing_types = query_types - cand_types
        score -= len(missing_types) * 35
        # Small tie-breaker for category match
        cat_overlap = cat_tokens & item_all_tokens
        score += len(cat_overlap) * 4
        if score > best_score:
            best_score = score
            best_photo = photo_url

    if best_photo and best_score >= 45:
        return best_photo

    if allow_static_fallback:
        fallback = fallback_dish_photo(clean_dish, category)
        if fallback:
            return fallback

    return ""


_BARE_MODIFIERS = {
    "veg",
    "vegetable",
    "egg",
    "chicken",
    "beef",
    "fish",
    "prawn",
    "prawns",
    "squid",
    "seafood",
    "mix",
    "mixed",
    "cheese",
    "mutton",
    "pork",
    "plain",
    "milk",
    "special",
}

_NON_DISH_LINE_RE = re.compile(
    r"(?i)(?:please\s+place|place\s+your\s+order|order\s+before|orders?\s+before|closing\s+time|opening\s+time|delivery\s+charge|delivery\s+fee|free\s+delivery|whatsapp|call\s+us|contact\s+us|hotline|tel\s*:|phone\s*:|\b07\d[\d\s-]{6,}|\b947\d{8}\b|📌|📞|☎️|⏰|🕒|🚚|📍)"
)


def _clean_line(raw: str) -> str:
    # Remove common WhatsApp bullets, emojis, stars, markdown symbols
    line = raw.strip()
    line = re.sub(r"^[\s•●▪▫▶►➤➢✓✔★☆🔥🍽🍛🍔🍕🥘🍗🥩🥚🐟🌶️\-\*#]+", "", line)
    line = line.replace("*", "").replace("_", " ").strip()
    return re.sub(r"\s+", " ", line)


def _strip_leading_index(line: str) -> str:
    # Remove list numbering like "10. Curries" or "11) Pittu" (but keep dish counts like "2 Parotta" or "8 String Hopper")
    return re.sub(r"^\d{1,3}\s*[\.\)]\s+", "", line).strip()


def _qualify_dish_name(dish_clean: str, category: str, section_hint: str | None) -> str:
    if dish_clean.lower() in _BARE_MODIFIERS:
        suffix = category
        if section_hint:
            sec_clean = re.sub(r"[^A-Za-z0-9\u0D80-\u0DFF\u0B80-\u0BFF &'-]+", "", section_hint).strip()
            if 2 <= len(sec_clean) <= 30 and sec_clean.lower() not in ("menu", "dinner", "food", "items"):
                suffix = sec_clean.title() if sec_clean.isupper() else sec_clean
        if suffix.lower() not in ("other food", "bundy packs"):
            return f"{dish_clean} {suffix}"[:72].strip()
    return dish_clean


def _extract_price(token: str) -> int | None:
    cleaned = re.sub(r"(?i)(rs\.?|lkr|/=|/-)", "", token).replace(",", "").strip()
    m = re.search(r"\b(\d{2,6})\b", cleaned)
    if not m:
        return None
    val = int(m.group(1))
    return val if 30 <= val <= 500_000 else None


def parse_menu_text(
    raw_text: str,
    db_photo_catalog: Iterable[tuple[str, str]] = (),
) -> list[dict]:
    """Parse pasted menu text in any language/style into categorized items with matched photos."""
    results: list[dict] = []
    seen_keys: set[tuple[str, int]] = set()
    current_section: str | None = None

    # Pre-split inline bullet-separated multi-dish lines (e.g., "• Veg 230 • Egg 270 • Chicken 530")
    expanded_lines: list[str] = []
    for raw_line in raw_text.splitlines():
        cleaned_raw = raw_line.strip()
        if not cleaned_raw:
            continue
        if cleaned_raw.count("•") >= 2:
            parts = [p.strip(" •-*") for p in cleaned_raw.split("•") if p.strip(" •-*")]
            if sum(1 for p in parts if _extract_price(p) is not None) >= 2:
                expanded_lines.extend(parts)
                continue
        expanded_lines.append(cleaned_raw)

    for raw_line in expanded_lines:
        line = _clean_line(raw_line)
        if not line or len(line) < 2:
            continue
        if _NON_DISH_LINE_RE.search(line):
            continue
        low_check = line.lower()
        if any(
            skip in low_check
            for skip in (
                "put your orders",
                "place your orders",
                "outsiders:",
                "exact location",
                "hotline",
            )
        ):
            continue

        # Strip leading list numbering ("10. Curries", "11. Pittu") & clock times ("6.30 pm")
        line = _strip_leading_index(line)
        if not line or len(line) < 2:
            continue
        line_no_times = re.sub(r"(?i)\b\d{1,2}[:.]\d{2}\s*(?:am|pm)\b", "", line)
        line_no_times = re.sub(r"(?i)\b\d{1,2}\s*(?:am|pm)\b", "", line_no_times).strip()

        # Check if this line has any price number (absorb optional .00/.50 decimals)
        price_matches = list(
            re.finditer(r"(?i)(?:(?:rs\.?|lkr)\s*)?(\d{1,3}(?:,\d{3})+|\d{2,6})(?:\.\d{1,2})?(?:\s*(?:/-|/=))?", line_no_times)
        )
        # Filter out small numbers that look like dish counts (e.g., "8 string hopper" with no price)
        price_matches = [
            m for m in price_matches
            if int(m.group(1).replace(",", "")) >= 30
        ]
        if not price_matches:
            # Likely a category/section header (e.g. "KOTTU", "10. Curries", "=== BIRIYANI ===")
            header = re.sub(r"[:=\[\]()]+", "", line).strip()
            if 2 <= len(header) <= 45:
                current_section = header
            continue

        line = line_no_times

        # Multi-portion line (2+ prices on same line, e.g. "Chicken Kottu Normal 850 / Full 1100" or "Normal 850 Full 1100")
        if len(price_matches) >= 2:
            first_start = price_matches[0].start()
            base_part = line[:first_start].strip(" -–—:•|/.")
            tail_part = line[first_start:]
            # Check if a portion word sits right at the end of base_part (e.g. "Chicken Kottu Normal 850 / Full 1100")
            base_words = base_part.split()
            leading_portion = None
            if base_words and base_words[-1].lower().strip("():-") in _PORTION_LABELS:
                leading_portion = _PORTION_LABELS[base_words[-1].lower().strip("():-")]
                base_part = " ".join(base_words[:-1]).strip(" -–—:•|/.")

            if len(base_part) >= 2:
                segments = [s for s in re.split(r"[/|,;]+", tail_part) if s.strip()]
                # Handle space-separated or hyphen-separated multi-portions ("850 Full 1100" or "800 - 1200")
                if len(segments) < len(price_matches):
                    segments = []
                    prev_end = first_start
                    for idx, pm in enumerate(price_matches):
                        seg_start = first_start if idx == 0 else prev_end
                        segments.append(line[seg_start:pm.end()])
                        prev_end = pm.end()
                # Extract prices first so we can detect descending Full/Half pairs (e.g. "320 / 160")
                seg_entries: list[tuple[str, int]] = []
                for seg in segments:
                    price = _extract_price(seg)
                    if price is None:
                        continue
                    seg_label = re.sub(r"(?i)(?:rs\.?|lkr|/[-=]|[=,]|\d|\.\d{1,2})+", "", seg).strip(" -–—:()•=")
                    seg_entries.append((seg_label, price))
                descending_two = (
                    len(seg_entries) == 2
                    and seg_entries[0][1] > seg_entries[1][1]
                    and not seg_entries[0][0]
                    and not seg_entries[1][0]
                    and leading_portion is None
                )
                parsed_any = False
                for idx, (seg_label, price) in enumerate(seg_entries):
                    portion = _PORTION_LABELS.get(seg_label.lower(), seg_label.title() if seg_label else None)
                    if portion is None and idx == 0 and leading_portion:
                        portion = leading_portion
                    if not portion:
                        if descending_two:
                            portion = "Full" if idx == 0 else "Half"
                        else:
                            portion = ["Normal", "Full", "Large"][idx] if idx < 3 else f"Option {idx + 1}"
                    category = infer_category(base_part, current_section)
                    dish_clean = _qualify_dish_name(base_part[:72].strip(), category, current_section)
                    full_name = f"{category} · {dish_clean} · {portion}"[:120]
                    key = (full_name.lower(), price)
                    if key not in seen_keys:
                        seen_keys.add(key)
                        results.append({
                            "category": category,
                            "dish": dish_clean,
                            "portion": portion,
                            "name": full_name,
                            "price": price,
                            "photo": match_dish_photo(dish_clean, category, db_photo_catalog),
                        })
                        parsed_any = True
                if parsed_any:
                    continue

        # Single-item line: take the last price match as the dish price
        last_price_match = price_matches[-1]
        price = int(last_price_match.group(1).replace(",", ""))
        if price < 30 or price > 500_000:
            continue

        dish_raw = (line[:last_price_match.start()] + " " + line[last_price_match.end():]).strip()
        dish_raw = re.sub(r"(?i)\b(rs\.?|lkr)\b", "", dish_raw)
        dish_raw = re.sub(r"\s*[—–\-]+\s*[—–\-]+\s*", " - ", dish_raw)
        dish_raw = re.sub(r"[\s\-–—:•|/=]+$", "", dish_raw).strip()
        dish_raw = re.sub(r"^[\s\-–—:•|/=]+", "", dish_raw).strip()
        if len(dish_raw) < 2:
            continue

        # Check if user already formatted "Category · Dish · Portion"
        if " · " in dish_raw:
            parts = [p.strip() for p in dish_raw.split(" · ") if p.strip()]
            if len(parts) == 3:
                category, dish_clean, portion = parts
            else:
                category = infer_category(dish_raw, current_section)
                dish_clean = dish_raw
                portion = "Single serving"
        else:
            # Extract trailing portion in parentheses or last word (e.g., "Chicken Kottu (Full)")
            portion = "Single serving"
            paren = re.search(r"\(([^)]{1,24})\)\s*$", dish_raw)
            if paren and paren.group(1).strip().lower() in _PORTION_LABELS:
                portion = _PORTION_LABELS[paren.group(1).strip().lower()]
                dish_raw = dish_raw[:paren.start()].strip(" -–—")
            else:
                words = dish_raw.split()
                if len(words) >= 2 and words[-1].lower() in _PORTION_LABELS:
                    portion = _PORTION_LABELS[words[-1].lower()]
                    dish_raw = " ".join(words[:-1]).strip(" -–—")
            category = infer_category(dish_raw, current_section)
            dish_clean = _qualify_dish_name(dish_raw[:72].strip(), category, current_section)

        full_name = f"{category} · {dish_clean} · {portion}"[:120]
        key = (full_name.lower(), price)
        if key not in seen_keys:
            seen_keys.add(key)
            results.append({
                "category": category,
                "dish": dish_clean,
                "portion": portion,
                "name": full_name,
                "price": price,
                "photo": match_dish_photo(dish_clean, category, db_photo_catalog),
            })

    return results[:250]
