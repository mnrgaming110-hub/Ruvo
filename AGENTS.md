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

## Ruvo Autonomous Engineering & Root-Cause Rules (Synced from `GEMINI.md`)

### Stack & Project Map
- **Mobile / Web App:** Flutter (`mobile/black_delivery_app/lib/` — `food_marketplace.dart`, `ruvo_ring.dart`, `saved_combos.dart`, `marketplace_device.dart`) + Android Kotlin ring/FCM services (`RuvoRingService.kt`, `RuvoFirebaseMessagingService.kt`).
- **Backend API:** Python FastAPI (`backend/app/api/food.py`, `menu_scan.py`, `whatsapp_pilot.py`, `core_status.py`) + services (`menu_importer.py`, `sessions.py`, `usage_limits.py`, `whatsapp.py`).
- **Database / Realtime / Auth:** Firebase/Firestore (`firestore.rules`), FCM push notifications, and Supabase (`delivery_platform/`).

### Core Execution Loop (Run Automatically Without Pausing)
Whenever a bug, broken flow, or feature task is reported in Ruvo, execute this complete 4-stage loop automatically in one continuous pass:
1. **End-to-End Trace:** Trace the full data path across Flutter UI/state -> FastAPI endpoints -> Firestore/Supabase queries -> FCM/RuvoRing notifications before editing any file.
2. **Root-Cause + Future Edge-Case Fix:** Fix the underlying root cause AND every connected screen, role (customer, kitchen, rider), or edge case (slow network, double-tap, null/undefined fields, app background/reload) where the same bug pattern can happen. Never patch only the single symptom mentioned.
3. **Clean, Original Code:** Write minimal, original, purpose-built logic. Do not copy-paste stale patterns from other files, and keep existing routes, API schemas, and Firestore/Supabase contracts intact.
4. **Mandatory Self-Verification Gate:** After applying edits, automatically run `flutter analyze` / `flutter test` in `mobile/black_delivery_app` and `pytest` in `backend` (for touched modules). Fix any error immediately before finishing.

### Safety & Verification Discipline (Permanent Rule)
- **Safety Git Commit Before Every Task:** Before making code edits for any task, create a safety git commit of the current working tree (excluding secrets such as `.env`, `key.properties`, `*.jks`, `GoogleService-Info.plist`, and service-account JSON files) so every change can be cleanly rolled back.
- **Post-Edit Verification:** After every edit, run `pytest` (in `backend`) and `flutter analyze` (in affected Flutter packages) and fix any failures before finishing.

### Ruvo Food Delivery Invariants (Never Break These)
- **Order Lifecycle:** State transitions (`placed -> accepted -> preparing -> picked_up -> delivered / cancelled`) must validate current state, prevent duplicate orders on double-taps/retries, and sync cleanly across customer, kitchen, and rider views + `RuvoRingService`.
- **Cart & Pricing:** Recalculate item totals, portion sizes, add-ons, delivery fees, and meal cutoffs on the backend (`backend/app/api/food.py`)—never trust stale client cart prices.
- **Resilience:** Handle loading, empty, timeout, and offline states gracefully without crashes or stuck spinners.
