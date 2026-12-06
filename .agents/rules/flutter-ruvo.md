---
trigger: glob
globs: "mobile/black_delivery_app/lib/**/*.dart"
---

# RUVO Flutter Rules (`mobile/black_delivery_app`)

## Scope & Architecture
- Active flavors: `com.blackdelivery.black_delivery_app.customer` (**RUVO Order**) and `com.blackdelivery.black_delivery_app.driver` (**RUVO Rider**). Do **NOT** touch `delivery_platform/` unless explicitly asked for Supabase work.
- Production roles are **Customer** and **Rider** only (riders own and edit their own menus; there is no separate restaurant role).
- Never import `dart:io` directly in `lib/` without conditional imports so Web PWA builds stay clean.

## Firestore Contracts (`ruvo-3fb3b`, Zero-PII)
- **`live_orders/{orderId}`:** Exact status enum is `pending`, `accepted`, `ready`, `picked_up`, `delivered`, `cancelled`. Every write MUST include `updated_at: FieldValue.serverTimestamp()` and match `firestore.rules` keys (`order_id`, `status`, `driver_id`, `driver_lat`, `driver_lng`, `updated_at`).
  - Use `RuvoFirebase.clearOrderLocation(orderId)` on GPS stop/dispose — never overwrite terminal `delivered`/`cancelled` back to `picked_up`.
- **`live_riders/{driverId}`:** Exact status enum is `available`, `busy`, `break_time`, `unavailable`, `emergency_off`. Every write MUST include `updated_at: FieldValue.serverTimestamp()`.
  - `pingMenuUpdated` must only `update({'updated_at': ...})` and never create a doc with hardcoded `status: 'available'`.
  - Never let stale Firestore `live_riders.status` override backend meal cutoffs (`order_cutoff_at`), newer `availability_updated_at`, or expired `return_at`.

## Cross-Platform Parity (Android + iOS Native + Web/PWA)
- Every Customer and Rider flow (auth/OTP, menu, checkout, live sync, push/ring alerts, maps/directions, WhatsApp contact, location sharing) must work on Android, iOS native, and Web/PWA.
- Always branch cleanly or catch `MissingPluginException` on native `MethodChannel` calls (`ruvo/directions`, `ruvo/contact`, `ruvo/notify`) with `url_launcher` fallbacks on iOS/Web.
- Avoid duplicate Android local alerts over `RuvoRingService` for ring events (`new_order`, `picked_up`, `delivered`), and never check phantom statuses like `arrived`.
- Keep `360px` narrow phone layouts overflow-free.
- Format multi-portion/categorized dish names with `" · "` (`Category · Dish · Portion`), chunk `/api/food/driver/menu/bulk` to `<= 100` items per request, preserve `?driver_id=` / `?rider=` deep-links, and normalize Sri Lankan `94...` digits for `wa.me` links.

## Verification
- After every Flutter edit, run `flutter analyze` and `flutter test --dart-define=RUVO_API_URL=https://ruvo-staging.de.deplexo.com` in `mobile/black_delivery_app` and fix any issues before finishing.
