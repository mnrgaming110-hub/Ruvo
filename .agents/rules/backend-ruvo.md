---
trigger: glob
globs: "backend/app/**/*.py"
---

# RUVO Backend Rules (`backend/app`)

## Scope & Architecture
- Active staging/production API is `backend/app` (FastAPI + Neon PostgreSQL, `https://ruvo-staging.de.deplexo.com`). Do **NOT** touch `delivery_platform/` unless explicitly asked for Supabase work.
- Production roles are **Customer (`customer`)** and **Rider (`driver`)** only (riders manage their own auto-provisioned catalog via `ensure_driver_catalog`; there is no separate restaurant role).
- Respect Deplexo's **128 MiB RAM** ceiling: keep SQLAlchemy pools small, use `defer(FoodItem.photo)` on menu queries, call `gc.collect()` after menu image scans, and never add heavy ML/image dependencies.

## Data Contracts & Invariants
- **Order Responses:** Always include `driver_id` in `order_response()` so Flutter's live order sync and rider pings preserve rider identity across create, list, edit, and cancel.
- **Firestore Alignment (`ruvo-3fb3b`):**
  - `live_orders` status enum: `pending`, `accepted`, `ready`, `picked_up`, `delivered`, `cancelled` (never emit phantom statuses like `arrived`).
  - `live_riders` status enum: `available`, `busy`, `break_time`, `unavailable`, `emergency_off`.
- **Availability & Cutoffs:** Return authoritative `availability`, `order_cutoff_at`, `return_at`, and `availability_updated_at` from `GET /api/food/menu`.
- **Pricing & Offer Identity:** Recalculate prices, offers, delivery fees, and cutoffs on the backend. Never strip product tiers (`budget`, `mini`, `family`, `jumbo`, `combo`) when matching prices or offers.
- **Photos:** Never generate `/640px-` Wikimedia Commons thumbnails (use `500px` in `photo_search.py`), and guard `menu_items()` / `get_menu_photo()` with `is_unreliable_photo_url()`.

## Cross-Platform Push & Web PWA Parity
- Every FCM notification in `fcm_push.py` must include Android high-priority config AND iOS `APNSConfig` (`apns-priority: "10"`, `sound="default"`), plus standards-based Web Push (`web_push.py`, `Urgency: high`, Apple/Google/Mozilla endpoints).
- Keep `ruvo_web.py` serving `display: "standalone"` manifests, `512px` Open Graph `og:image` tags, and dynamic HTML-escaped `?driver_id=<id>` OG previews for `/app/order/`.

## Verification & Security
- Never read, print, log, or commit `.env`, Firebase service-account JSON, or secrets.
- After every backend edit, run `pytest` in `backend` and fix any failures before finishing.
