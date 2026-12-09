# RUVO Project Rules (Always Active)

1. **Research first, never copy or hardcode:**
   - Research real-world best practices and official docs before building features.
   - Never hardcode specific hotels, menus, or flyers — every feature (menu scanning, photo matching, offers, categories, timers) must work generally for any rider and any customer.
   - Keep separate domains cleanly separated: never reuse fuzzy photo-matching tokenizers for price/offer identity matching (product tiers like `budget`, `mini`, `family`, `jumbo`, `combo` must never be stripped when matching prices or offers).

2. **Verify before shipping:**
   - Run backend tests (including collision/edge-case tests), `flutter analyze`, and `flutter test` (including `360px` phone-width layout checks for new UI cards/headers).
   - Always pass `--dart-define=RUVO_API_URL=https://ruvo-staging.de.deplexo.com` (or use `scripts/build_release.ps1`) and run `scripts/smoke_test.py` after every backend deploy.

3. **Be direct and honest:**
   - Check live logs and docs before diagnosing errors; never guess.

4. **Finish Before Expanding (Core-Stability Gate):**
   - Protect RUVO from premature scope expansion. Before building any new advanced feature, verify the core revenue loop (Sign-in → Menu → Place Order → Rider Accept → Deliver → Repeat Order) is 100% stable and measured with real users.
   - If a new feature idea risks destabilizing the core or delaying real customer orders, flag it clearly and recommend finishing/validating the current release first.

# Ruvo Autonomous Engineering & Root-Cause Rules

## Stack & Project Map
- **Active Production / Staging Codebase:**
  - **Mobile / Web App:** Flutter (`mobile/black_delivery_app/lib/` — flavors: `com.blackdelivery.black_delivery_app.customer` [RUVO Order] and `com.blackdelivery.black_delivery_app.driver` [RUVO Rider]) + Android Kotlin ring/FCM services (`mobile/black_delivery_app/android/app/src/main/kotlin/` — `RuvoRingService.kt`, `RuvoFirebaseMessagingService.kt`).
  - **Backend API:** Python FastAPI + PostgreSQL (`backend/app`, staging API `https://ruvo-staging.de.deplexo.com`) — routers (`food.py`, `menu_scan.py`, `ruvo_web.py`, `availability.py`, `auth.py`, `devices.py`, `whatsapp_pilot.py`) + services (`menu_importer.py`, `photo_search.py`, `sessions.py`, `fcm_push.py`, `web_push.py`).
  - **Realtime / Push:** Cloud Firestore (`ruvo-3fb3b`, strictly zero-PII `live_riders` and `live_orders` collections defined in `firestore.rules`) + FCM / Web Push notifications.
  - **Scope Boundary:** Do **NOT** touch `delivery_platform/` when fixing or updating the live app unless explicitly asked for Supabase work.
- **Roles:** Customer and Rider only (Riders own and edit their own menus; there is **NO** separate restaurant or kitchen role).

## Core Execution Loop (Run Automatically Without Pausing)
Whenever I report a bug, broken flow, or feature task in Ruvo, execute this complete 4-stage loop automatically in one continuous pass:
1. **End-to-End Trace:** Trace the full data path across Flutter UI/state -> FastAPI endpoints -> Firestore (`live_riders` / `live_orders`) queries -> FCM/`RuvoRingService` notifications before editing any file.
2. **Root-Cause + Future Edge-Case Fix:** Fix the underlying root cause AND every connected screen, role (customer, rider), or edge case (slow network, double-tap, null/undefined fields, app background/reload) where the same bug pattern can happen. Never patch only the single symptom mentioned.
3. **Clean, Original Code:** Write minimal, original, purpose-built logic. Do not copy-paste stale patterns from other files, and keep existing routes, API schemas, and Firestore contracts intact.
4. **Mandatory Self-Verification Gate:** After applying edits, automatically run `flutter analyze` / `flutter test` in `mobile/black_delivery_app` (always passing `--dart-define=RUVO_API_URL=https://ruvo-staging.de.deplexo.com`) and `pytest` in `backend` (for touched modules). Fix any error immediately before finishing.

## Safety & Verification Discipline (Permanent Rule)
- **Safety Git Commit Before Every Task:** Before making code edits for any task, create a safety git commit of the current working tree (excluding secrets such as `.env`, `key.properties`, `*.jks`, `GoogleService-Info.plist`, and service-account JSON files) so every change can be cleanly rolled back.
- **Build & Test Rules:** Always pass `--dart-define=RUVO_API_URL=https://ruvo-staging.de.deplexo.com` for Flutter checks, keep `360px` mobile layouts safe (no text clipping, wrapping overflow, or button overlap), and never strip product tiers (`budget`, `mini`, `family`, `jumbo`, `combo`) when matching prices or offers.
- **Post-Edit Verification:** After every edit, run `pytest` (in `backend`) and `flutter analyze` (in `mobile/black_delivery_app`) and fix any failures before finishing.

## Ruvo Food Delivery Invariants (Never Break These)
- **Firestore `live_orders` Contract (`ruvo-3fb3b`):** Exact status enum is `pending`, `accepted`, `ready`, `picked_up`, `delivered`, `cancelled`. Every write MUST include `updated_at: FieldValue.serverTimestamp()` and match the exact `firestore.rules` schema keys (`order_id`, `status`, `driver_id`, `driver_lat`, `driver_lng`, `updated_at`).
- **Firestore `live_riders` Contract (`ruvo-3fb3b`):** Exact status enum is `available`, `busy`, `break_time`, `unavailable`, `emergency_off`. Every write MUST include `updated_at: FieldValue.serverTimestamp()` and match the exact `firestore.rules` schema keys (`driver_id`, `name`, `status`, `return_at`, `updated_at`, `last_order_ping_at`).
- **Order Lifecycle:** State transitions (`pending -> accepted -> ready -> picked_up -> delivered` / `cancelled`) must validate current state, prevent duplicate orders on double-taps/retries, and sync cleanly across customer and rider views + `RuvoRingService`.
- **Cart & Pricing:** Recalculate item totals, portion sizes, add-ons, delivery fees, and meal cutoffs on the backend (`backend/app/api/food.py`)—never trust stale client cart prices.
- **Resilience:** Handle loading, empty, timeout, and offline states gracefully without crashes or stuck spinners.
- **Cross-Platform Parity (Android + iOS Native & Web/PWA):** Every Ruvo Customer and Rider flow (auth/OTP, menu, checkout, live Firestore sync, push/ring alerts, and location sharing) must work on BOTH Android (APK/AAB + Chrome) and iOS (native iOS build + Safari/Home Screen PWA). Never break iOS WebKit constraints (user-gesture push permission prompts, `display: "standalone"` manifest, visible notifications, and graceful foreground-only GPS/sync fallback when iOS suspends background tabs) or Android native services (`RuvoRingService`, FCM).
- **WhatsApp-to-Ruvo Growth Loop:** Preserve `?driver_id=<id>` (and `?rider=<id>`) deep-link menu filtering in `FoodBuyerScreen`, Rider one-tap "Share Menu on WhatsApp" (`buildRuvoWhatsAppMenuShareText`), direct `wa.me/94...` order contact buttons with encoded order IDs, and server-rendered `512px` Open Graph preview tags (dynamic per `?driver_id=`) in `backend/app/api/ruvo_web.py`.

## Ruvo Autonomous Engineering & Root-Cause Rules (Synced from `GEMINI.md`)

### Stack & Project Map
- **Active Production / Staging Codebase:**
  - **Mobile / Web App:** Flutter (`mobile/black_delivery_app/lib/` — flavors: `com.blackdelivery.black_delivery_app.customer` [RUVO Order] and `com.blackdelivery.black_delivery_app.driver` [RUVO Rider]) + Android Kotlin ring/FCM services (`mobile/black_delivery_app/android/app/src/main/kotlin/` — `RuvoRingService.kt`, `RuvoFirebaseMessagingService.kt`).
  - **Backend API:** Python FastAPI + PostgreSQL (`backend/app`, staging API `https://ruvo-staging.de.deplexo.com`) — routers (`food.py`, `menu_scan.py`, `ruvo_web.py`, `availability.py`, `auth.py`, `devices.py`, `whatsapp_pilot.py`) + services (`menu_importer.py`, `photo_search.py`, `sessions.py`, `fcm_push.py`, `web_push.py`).
  - **Realtime / Push:** Cloud Firestore (`ruvo-3fb3b`, strictly zero-PII `live_riders` and `live_orders` collections defined in `firestore.rules`) + FCM / Web Push notifications.
  - **Scope Boundary:** Do **NOT** touch `delivery_platform/` when fixing or updating the live app unless explicitly asked for Supabase work.
- **Roles:** Customer and Rider only (Riders own and edit their own menus; there is **NO** separate restaurant or kitchen role).

### Core Execution Loop (Run Automatically Without Pausing)
Whenever a bug, broken flow, or feature task is reported in Ruvo, execute this complete 4-stage loop automatically in one continuous pass:
1. **End-to-End Trace:** Trace the full data path across Flutter UI/state -> FastAPI endpoints -> Firestore (`live_riders` / `live_orders`) queries -> FCM/`RuvoRingService` notifications before editing any file.
2. **Root-Cause + Future Edge-Case Fix:** Fix the underlying root cause AND every connected screen, role (customer, rider), or edge case (slow network, double-tap, null/undefined fields, app background/reload) where the same bug pattern can happen. Never patch only the single symptom mentioned.
3. **Clean, Original Code:** Write minimal, original, purpose-built logic. Do not copy-paste stale patterns from other files, and keep existing routes, API schemas, and Firestore contracts intact.
4. **Mandatory Self-Verification Gate:** After applying edits, automatically run `flutter analyze` / `flutter test` in `mobile/black_delivery_app` (always passing `--dart-define=RUVO_API_URL=https://ruvo-staging.de.deplexo.com`) and `pytest` in `backend` (for touched modules). Fix any error immediately before finishing.

### Safety & Verification Discipline (Permanent Rule)
- **Safety Git Commit Before Every Task:** Before making code edits for any task, create a safety git commit of the current working tree (excluding secrets such as `.env`, `key.properties`, `*.jks`, `GoogleService-Info.plist`, and service-account JSON files) so every change can be cleanly rolled back.
- **Build & Test Rules:** Always pass `--dart-define=RUVO_API_URL=https://ruvo-staging.de.deplexo.com` for Flutter checks, keep `360px` mobile layouts safe (no text clipping, wrapping overflow, or button overlap), and never strip product tiers (`budget`, `mini`, `family`, `jumbo`, `combo`) when matching prices or offers.
- **Post-Edit Verification:** After every edit, run `pytest` (in `backend`) and `flutter analyze` (in `mobile/black_delivery_app`) and fix any failures before finishing.

### Ruvo Food Delivery Invariants (Never Break These)
- **Firestore `live_orders` Contract (`ruvo-3fb3b`):** Exact status enum is `pending`, `accepted`, `ready`, `picked_up`, `delivered`, `cancelled`. Every write MUST include `updated_at: FieldValue.serverTimestamp()` and match the exact `firestore.rules` schema keys (`order_id`, `status`, `driver_id`, `driver_lat`, `driver_lng`, `updated_at`).
- **Firestore `live_riders` Contract (`ruvo-3fb3b`):** Exact status enum is `available`, `busy`, `break_time`, `unavailable`, `emergency_off`. Every write MUST include `updated_at: FieldValue.serverTimestamp()` and match the exact `firestore.rules` schema keys (`driver_id`, `name`, `status`, `return_at`, `updated_at`, `last_order_ping_at`).
- **Order Lifecycle:** State transitions (`pending -> accepted -> ready -> picked_up -> delivered` / `cancelled`) must validate current state, prevent duplicate orders on double-taps/retries, and sync cleanly across customer and rider views + `RuvoRingService`.
- **Cart & Pricing:** Recalculate item totals, portion sizes, add-ons, delivery fees, and meal cutoffs on the backend (`backend/app/api/food.py`)—never trust stale client cart prices.
- **Resilience:** Handle loading, empty, timeout, and offline states gracefully without crashes or stuck spinners.
- **Cross-Platform Parity (Android + iOS Native & Web/PWA):** Every Ruvo Customer and Rider flow (auth/OTP, menu, checkout, live Firestore sync, push/ring alerts, and location sharing) must work on BOTH Android (APK/AAB + Chrome) and iOS (native iOS build + Safari/Home Screen PWA). Never break iOS WebKit constraints (user-gesture push permission prompts, `display: "standalone"` manifest, visible notifications, and graceful foreground-only GPS/sync fallback when iOS suspends background tabs) or Android native services (`RuvoRingService`, FCM).
- **WhatsApp-to-Ruvo Growth Loop:** Preserve `?driver_id=<id>` (and `?rider=<id>`) deep-link menu filtering in `FoodBuyerScreen`, Rider one-tap "Share Menu on WhatsApp" (`buildRuvoWhatsAppMenuShareText`), direct `wa.me/94...` order contact buttons with encoded order IDs, and server-rendered `512px` Open Graph preview tags (dynamic per `?driver_id=`) in `backend/app/api/ruvo_web.py`.

## Repository memory and execution control (mandatory)
Before any task, including NEXT and scheduled execution, read AGENTS.md, MASTER_PLAN.md, TASK_REGISTRY.json, PROJECT_STATE.json, ERROR_HISTORY.json, HANDOVER.md and VERIFICATION_LOG.md at the current engineering branch head. Treat these as canonical project state; do not use chat history as authority. Claim only dependency-ready unfinished tasks using the execution controller and an atomic non-force Git ref update against the observed head. Parallelize disjoint tasks only. Never repeat verified activities without specific new regression evidence. Record failed solutions and evidence, run targeted regression tests plus existing mandatory safety gates, update all affected ledgers and HANDOVER.md on every execution. Never mark success solely from a proposal or a green unrelated workflow. No paid services, unauthorized deployments, production writes or merges. If lock acquisition or ledger persistence is unavailable, stop engineering mutations and report the blocker. Read-only periodic health observations are recurring by design; do not repeat implementation tasks. Do not store secrets or personal data.

## Autonomous execution mandate
Execute the existing approved eight-phase plan until independently verified. Recover state from GitHub every run; skip completed work, claim and execute eligible disjoint tasks in parallel, resolve routine blockers independently, test and persist evidence and continuation before limits. Continue other work if a track is blocked. Existing hourly automation resumes without NEXT. Store routine reports in GitHub; contact the owner only for necessary personal authorization, credentials, payment, external verification or final completion. Preserve all security controls, zero-cost restrictions, and release approval. Do not substitute plans or reports for execution.
