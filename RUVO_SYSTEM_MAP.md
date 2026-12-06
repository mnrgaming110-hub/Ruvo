# RUVO System Map (Production / Staging Baseline)

> **Scope:** Active live codebase only — `mobile/black_delivery_app` (Flutter + Android Kotlin) + `backend/app` (FastAPI + PostgreSQL, staging `https://ruvo-staging.de.deplexo.com`) + Cloud Firestore (`ruvo-3fb3b`, `firestore.rules`). `delivery_platform/` (Supabase scaffold) is excluded.
> **Flavors:** `com.blackdelivery.black_delivery_app.customer` (**RUVO Order**) and `com.blackdelivery.black_delivery_app.driver` (**RUVO Rider**).
> **Roles:** Customer (`customer`) and Rider (`driver`) only. Riders own and edit their own menus via an auto-provisioned internal `seller` catalog record (`ensure_driver_catalog`); there is no separate restaurant role in production.

---

## 1. Backend API Endpoint Map (`backend/app/api/` & `backend/app/main.py`)

> Note: Flutter's `ruvoRequest()` (`mobile/black_delivery_app/lib/main.dart:1804`) only sends `GET` (when `body == null`) or `POST` (when `body != null`).

### 1.1 Health & Core (`backend/app/main.py`, `backend/app/api/core_status.py`, `backend/app/api/ruvo_web.py`)

| Method & Path | Backend Handler | Flutter Caller (`mobile/black_delivery_app/lib/`) | Notes |
|---|---|---|---|
| `GET /` | `main.py:root` | *(none)* | Health/banner |
| `GET /health` | `main.py:health` | *(none — smoke test / infra)* | Returns feature readiness |
| `GET /health/db` | `main.py:database_health` | *(none — smoke test / infra)* | PostgreSQL connectivity check |
| `GET /api/app/version` | `ruvo_web.py:native_app_version` | `main.dart:_BlackDeliveryAppState._checkForAppUpdate` (L101) | Android update banner check |
| `GET /app`, `/app/`, `/app/order/`, `/app/rider/`, `/app/{role}/manifest.json`, `/app/flutter_bootstrap.js`, `/app/version.json`, `/app/push-key.json` | `ruvo_web.py:mount_ruvo_web` | Web PWA shell (`ruvo_web/index.html`, `ruvo-push.js`) | Serves Customer & Rider PWAs |
| `GET /api/dev/core/status` | `core_status.py:run_core_checks` | *(none — dev localhost only)* | Mounted only when `app_env == "development"` |

### 1.2 Authentication (`backend/app/api/auth.py` — prefix `/api/auth`)

| Method & Path | Backend Handler | Flutter Caller | Notes |
|---|---|---|---|
| `POST /api/auth/request-otp` | `request_registration_otp` | `main.dart:requestRegistrationCode` → `postRegistration('request-otp', ...)` (L1961) | Phone/WhatsApp OTP |
| `POST /api/auth/verify-otp` | `verify_registration` | `main.dart:_OtpVerificationScreenState` → `postRegistration('verify-otp', ...)` (L2253) | Issues JWT + refresh token |
| `POST /api/auth/request-email-otp` | `request_email_registration_otp` | `main.dart:requestEmailRegistrationCode` → `postRegistration('request-email-otp', ...)` (L1941) | Email OTP (Brevo/SMTP) |
| `POST /api/auth/verify-email-otp` | `verify_email_registration` | `main.dart:_OtpVerificationScreenState` → `postRegistration('verify-email-otp', ...)` (L2249) | Issues JWT + refresh token |
| `POST /api/auth/refresh` | `refresh_auth` | `main.dart:_RuvoSession._rotate` (L442) | Rotating refresh token (`rotation_id`) |
| `POST /api/auth/logout` | `logout_auth` | `main.dart:_RuvoSession.signOut` (L552) | Revokes session; sets rider `DriverAvailability.status = "logged_out"` |
| `POST /api/auth/register-password` | `register_password_auth` | *(uncalled by Flutter)* | Backend-only password registration |
| `POST /api/auth/login-password` | `login_password_auth` | *(uncalled by Flutter)* | Backend-only password login |

### 1.3 Push Devices (`backend/app/api/devices.py` — prefix `/api/devices`)

| Method & Path | Backend Handler | Flutter Caller | Notes |
|---|---|---|---|
| `POST /api/devices/fcm-token` | `register_fcm_token` | `ruvo_firebase.dart:RuvoFirebase.registerSession` (L297); `main.dart:_SessionHomeState._restoreWebPush` (L662) & `_toggleWebPush` (L682) | Registers Android/iOS FCM token or Web Push subscription |
| `POST /api/devices/fcm-token/unregister` | `unregister_fcm_token` | `ruvo_firebase.dart:RuvoFirebase.clearSession` (L355); `main.dart:_RuvoSession.signOut` (L540); `main.dart:_SessionHomeState._toggleWebPush` (L682) | Removes push token on sign-out / toggle off |
| `DELETE /api/devices/fcm-token` | `unregister_fcm_token` | *(uncalled — Flutter uses `POST .../unregister`)* | Alias of unregister |

### 1.4 Rider Availability & Cutoffs (`backend/app/api/availability.py` — prefix `/api/driver`)

| Method & Path | Backend Handler | Flutter Caller | Notes |
|---|---|---|---|
| `GET /api/driver/availability` | `get_driver_availability` | `main.dart:AvailabilityController.loadFromServer` (L2582); `driver_marketplace.dart:_DriverCatalogScreenState._loadCutoff` (L89) | Auto-restores expired `return_at` |
| `POST /api/driver/availability` | `update_driver_availability` | `main.dart:AvailabilityController._syncToServer` (L2640, L2647) | Updates status, `return_at`, working schedule |
| `PUT /api/driver/availability` | `update_driver_availability` | *(uncalled — Flutter uses `POST`)* | Alias of POST |
| `POST /api/driver/cutoff` | `update_driver_order_cutoff` | `driver_marketplace.dart:_DriverCatalogScreenState._setCutoff` (L118) | One-off manual meal cutoff |
| `POST /api/driver/daily-cutoffs` | `update_driver_daily_cutoffs` | `driver_marketplace.dart:_DriverCatalogScreenState._saveDailyCutoffs` (L165) | Auto-repeating daily meal cutoff slots (SL UTC+05:30) |

### 1.5 Food Menu, Orders, GPS & Earnings (`backend/app/api/food.py` & `menu_scan.py` — prefix `/api/food`)

| Method & Path | Backend Handler | Flutter Caller | Notes |
|---|---|---|---|
| `GET /api/food/menu` | `food.py:get_menu` | `food_marketplace.dart:_FoodBuyerScreenState._load` (L387) | Public catalog + active riders (hides `logged_out` riders) |
| `GET /api/food/photo?url=...` | `food.py:proxy_food_photo` | `main.dart:ruvoPhotoUrl` (L1773, Web PWA only) | CORS-safe streaming image proxy for whitelisted hosts |
| `GET /api/food/menu/{item_id}/photo` | `food.py:get_menu_photo` | Returned as relative `photo` URL by `/api/food/menu`, resolved via `main.dart:ruvoPhotoUrl` | Serves base64 DB photos or 307 redirect |
| `POST /api/food/orders` | `food.py:create_food_order` | `food_marketplace.dart:_FoodBuyerScreenState._orderComboDirect` (L938); `food_marketplace.dart:_FoodCartSheetState._order` (L3712) | Idempotent via `request_key`; recalculates effective offer prices |
| `GET /api/food/orders` | `food.py:get_food_orders` | `food_marketplace.dart:_FoodOrdersScreenState._load` (L4872) | Customer (or legacy seller) order history |
| `POST /api/food/orders/delete` | `food.py:delete_customer_orders` | `food_marketplace.dart:_FoodOrdersScreenState._deleteOrders` (L5052) | Soft-hides `delivered`/`cancelled` orders via `HiddenFoodOrder` |
| `POST /api/food/orders/{order_id}/change` | `food.py:change_pending_order` | `food_marketplace.dart:_FoodOrdersScreenState._changePendingOrder` (L5676) | Customer edits quantities or cancels a `pending` order |
| `POST /api/food/orders/{order_id}/rate` | `food.py:rate_food_order` | `food_marketplace.dart:_FoodOrdersScreenState._rateOrder` (L5726) | Customer rates a `delivered` order (1–5 stars) |
| `GET /api/food/orders/{order_id}/location` | `food.py:get_order_location` | `driver_marketplace.dart:_CustomerOrderLocationState._refresh` (L2778) | Customer polls live rider GPS (`picked_up` only, 45s freshness) |
| `GET /api/food/driver/menu` | `food.py:get_driver_menu` | `driver_marketplace.dart:_DriverCatalogScreenState._load` (L389, with `?compact_photos=true`) | Auto-provisions rider's own menu catalog |
| `POST /api/food/driver/menu` | `food.py:save_driver_menu_item` | `driver_marketplace.dart:_DriverDishEditorState._save` (L2098) | Create or edit a single menu item |
| `POST /api/food/driver/menu/bulk` | `food.py:bulk_save_driver_menu` | `driver_marketplace.dart:_DriverDishEditorState._save` (L2054, multi-portion); `driver_marketplace.dart:_DriverPasteMenuScreenState._saveAll` (L3828) | Upserts up to 100 items or applies batch offers |
| `POST /api/food/driver/menu/import-text` | `food.py:import_driver_menu_text` | `driver_marketplace.dart:_DriverPasteMenuScreenState._parseText` (L3771) | Parses pasted menu text + online photo lookup |
| `POST /api/food/driver/menu/scan` | `menu_scan.py:scan_price_list` | `main.dart:_DriverDashboardState._buildMenuTab` (`scanPriceList`, L4327) | Gemini 3.8 Flash (with fallbacks + OpenAI fallback) menu photo OCR |
| `POST /api/food/driver/menu/{item_id}/availability` | `food.py:update_driver_menu_availability` | `driver_marketplace.dart:_DriverCatalogScreenState._changeAvailability` (L589) | Toggle single dish ON/OFF |
| `POST /api/food/driver/menu/category-availability` | `food.py:set_driver_category_availability` | `driver_marketplace.dart:_DriverCatalogScreenState._toggleCategory` (L352) | Toggle entire category ON/OFF |
| `POST /api/food/driver/menu/clear-offers` | `food.py:clear_driver_menu_offers` | `driver_marketplace.dart:_DriverCatalogScreenState._clearAllOffers` (L507) | Reverts all discounted dishes to `original_price` |
| `POST /api/food/driver/menu/{item_id}/delete` | `food.py:delete_driver_menu_item_post` | `driver_marketplace.dart:_DriverCatalogScreenState._deleteItem` (L463) | Deletes (or soft-deletes if ordered) a dish |
| `DELETE /api/food/driver/menu/{item_id}` | `food.py:delete_driver_menu_item` | *(uncalled — Flutter uses `POST .../delete`)* | Alias of POST delete |
| `POST /api/food/driver/menu/delete-all` | `food.py:delete_all_driver_menu_items` | `driver_marketplace.dart:_DriverCatalogScreenState._deleteAllMenu` (L550) | Soft-deletes all rider dishes |
| `GET /api/food/driver/orders` | `food.py:get_driver_orders` | `main.dart:_DriverDashboardState._fetchDashboardOrders` (L2918); `main.dart:_FoodOrderListScreenState.loadOrders` (L5166) | Active/pending queue (+ optional WhatsApp pilot `guest_requests`) |
| `GET /api/food/driver/history` | `food.py:get_driver_history` | `main.dart:_DriverDashboardState._fetchDashboardOrders` (L2927); `main.dart:_FoodOrderListScreenState.loadOrders` (L5166) | Delivered orders history |
| `POST /api/food/driver/orders/delete` | `food.py:delete_driver_orders` | `main.dart:_DriverDashboardState._deleteHistoryOrders` (L2850) | Soft-hides delivered/cancelled orders for rider |
| `POST /api/food/driver/orders/{order_id}/status` | `food.py:update_driver_order_status` | `main.dart:_DriverDashboardState._updateOrderStatus` (L3109); `_bulkUpdateOrders` (L3187); `_FoodOrderListScreenState.updateOrder` (L5206) | Accepts `accepted`, `ready`, `picked_up`, `delivered`, `start_delivery` |
| `POST /api/food/driver/orders/{order_id}/unavailable` | `food.py:report_driver_order_unavailable` | `main.dart:_DriverDashboardState._reportOrderUnavailable` (L3245) | Removes sold-out items or cancels order + alerts customer |
| `POST /api/food/driver/orders/{order_id}/location` | `food.py:set_order_location` | `driver_marketplace.dart:_DriverLocationSharingState._publish` / `_disableAfter` (L2429, L2520, L2586) | Single-order GPS update / stop sharing |
| `POST /api/food/driver/location` | `food.py:share_driver_location` | `driver_marketplace.dart:_DriverLocationSharingState._publish` / `_disableAfter` (L2428, L2520, L2586) | Multi-order GPS broadcast for all `picked_up` orders |
| `GET /api/food/driver/earnings` | `food.py:get_driver_earnings` | `main.dart:_DriverEarningsScreenState._load` (L5748) | Today / 7-day / lifetime payouts & ratings |
| `GET /api/food/seller/menu` | `food.py:get_seller_menu` | `food_marketplace.dart:_FoodSellerScreenState._load` (L4383) | **Legacy seller role** |
| `POST /api/food/seller/menu` | `food.py:save_seller_item` | `food_marketplace.dart:_FoodSellerScreenState._save` (L4552) | **Legacy seller role** |
| `GET /api/food/seller/driver-access` | `food.py:get_seller_driver_access` | `seller_driver_access.dart:_SellerDriverAccessState.load` (L20, L32) | **Legacy seller role** |
| `POST /api/food/seller/driver-access` | `food.py:set_seller_driver_access` | `seller_driver_access.dart:_SellerDriverAccessState.update` (L20, L45) | **Legacy seller role** |
| `POST /api/food/orders/{order_id}/status` | `food.py:update_order_status` | `food_marketplace.dart:_FoodOrdersScreenState._changeStatus` (L4899) | **Legacy seller role** (`accepted`/`ready`) |

### 1.6 Legacy Delivery Requests (`backend/app/api/delivery.py` — prefix `/api/deliveries`)

| Method & Path | Backend Handler | Flutter Caller | Notes |
|---|---|---|---|
| `POST /api/deliveries` | `create_delivery_request` | `main.dart:_DeliveryFormState.submit` (L2140) | Legacy parcel screen (unreachable from `_SessionHome`) |
| `GET /api/deliveries/my` | `get_my_delivery_requests` | `main.dart:_CustomerDashboardState.loadDeliveries` (L1995) | Legacy parcel screen (unreachable from `_SessionHome`) |
| `POST /api/deliveries/{request_id}/instructions/translate` | `translate_instructions` | *(uncalled by Flutter)* | OpenAI translation endpoint |

### 1.7 Optional WhatsApp Pilot (`backend/app/api/whatsapp_pilot.py` — prefix `/pilot`, mounted only when `whatsapp_pilot_driver_id` is set)

| Method & Path | Backend Handler | Flutter Caller | Notes |
|---|---|---|---|
| `POST /pilot/api/rider/requests/{request_id}/status` | `update_guest_request` | `main.dart:_DriverDashboardState._updateGuestOrder` (L2728) | Updates guest WhatsApp requests |
| `GET /pilot/menu/{driver_id}`, `/pilot/delivery`, `/pilot/pilot.js`, `/pilot/pilot.css`, `GET /pilot/api/menu/{driver_id}`, `POST /pilot/api/menu/{driver_id}/requests`, `POST /pilot/api/delivery`, `POST /pilot/api/rider-login` | `whatsapp_pilot.py` | `backend/app/pilot_web/pilot.js` (Web pilot UI) | Not called by Flutter |

---

## 2. Cloud Firestore (`ruvo-3fb3b`) Read/Write Map

> **Important:** `RuvoFirebase.initialize()` (`ruvo_firebase.dart:75`) returns immediately on Web (`if (kIsWeb) return;`). All Firestore live sync runs on **Android & iOS native only** (authenticated via Firebase Anonymous Auth); Web PWA relies on HTTP polling + Web Push. FastAPI never reads or writes Firestore.

### 2.1 Collection `live_riders/{driverId}`
- **Rules (`firestore.rules:135-160, 195-211`):**
  - Allowed keys: `driver_id` (int > 0, immutable), `name` (string 1..80), `status` (`available` | `busy` | `break_time` | `unavailable` | `emergency_off`), `return_at` (optional string ≤ 40 or null), `updated_at` (required `FieldValue.serverTimestamp()`), `last_order_ping_at` (optional timestamp or null).
  - Required keys on create & update: `driver_id`, `name`, `status`, `updated_at`. Delete: denied.

| Operation | Flutter Method (`ruvo_firebase.dart`) | Callers | Fields Written / Read |
|---|---|---|---|
| **Write (`set`, merge)** | `publishRiderAvailability` (L380) | `main.dart:AvailabilityController._publishLiveStatus` (L2545); `main.dart:_RuvoSession.signOut` (L562, writes `'unavailable'`) | `driver_id`, `name`, `status`, `return_at`, `updated_at: serverTimestamp()` |
| **Write (`update` → fallback `set`)** | `pingMenuUpdated` (L441) | `driver_marketplace.dart:_DriverCatalogScreenState._pingMenuChanged` (L408 — called after cutoff, category toggle, dish edit, delete, clear offers, delete all, paste import, availability toggle); `main.dart:_DriverDashboardState._reportOrderUnavailable` (L3266) | `updated_at: serverTimestamp()` (fallback `set` creates doc with `status: 'available'`, `return_at: null`) |
| **Write (`update` → fallback `set`)** | `pingRiderNewOrder` (L471) | `food_marketplace.dart:_orderComboDirect` (L969); `_FoodCartSheetState._order` (L3751, L3759); `_FoodOrdersScreenState._changePendingOrder` (L5703) | `updated_at: serverTimestamp()`, `last_order_ping_at: serverTimestamp()` (fallback `set` creates doc) |
| **Read (collection stream)** | `streamLiveRiders` (L418) | `food_marketplace.dart:_FoodBuyerScreenState.initState` (L285); `_FoodCartSheetState.initState` (L3536) | Streams all docs; merges `status` into `_drivers` and reloads `/api/food/menu` when `updated_at` changes |
| **Read (doc stream)** | `streamRiderOrderPing` (L515) | `main.dart:_DriverDashboardState.initState` (L3498) | Listens to `last_order_ping_at` on `live_riders/{driverId}` to trigger `_fetchDashboardOrders()` |

### 2.2 Collection `live_orders/{orderId}`
- **Rules (`firestore.rules:162-188, 214-231`):**
  - Allowed keys: `order_id` (int > 0, immutable), `status` (`pending` | `accepted` | `ready` | `picked_up` | `delivered` | `cancelled`), `driver_id` (optional int 1..9999999999 or null), `driver_lat` (optional number -90..90 or null), `driver_lng` (optional number -180..180 or null), `updated_at` (required `FieldValue.serverTimestamp()`).
  - Required keys on create & update: `order_id`, `status`, `updated_at`. `list` & `delete`: denied (`get` only).

| Operation | Flutter Method (`ruvo_firebase.dart`) | Callers | Fields Written / Read |
|---|---|---|---|
| **Write (`set`, merge)** | `publishOrderLive` (L532) | `food_marketplace.dart:_orderComboDirect` (L960, `'pending'`); `_FoodCartSheetState._order` (L3742, `'pending'`); `_FoodOrdersScreenState._changeStatus` (L4905); `_changePendingOrder` (L5694, `'cancelled'` or `'updated'`*); `main.dart:_DriverDashboardState._updateOrderStatus` (L3114); `_bulkUpdateOrders` (L3194); `_reportOrderUnavailable` (L3259); `driver_marketplace.dart:_DriverLocationSharingState._publish` (L2533, `'picked_up'` + GPS); `_disableAfter` (L2578, `'picked_up'` + `clearLocation: true`) | `order_id`, `status`, `updated_at: serverTimestamp()`, optional `driver_id`, `driver_lat`, `driver_lng` (clears lat/lng to `null` when `clearLocation` or `delivered`/`cancelled`) |
| **Read (doc stream)** | `streamOrderLive` (L577) | `food_marketplace.dart:_FoodOrdersScreenState._syncLiveOrderListeners` (L4772); `driver_marketplace.dart:_CustomerOrderLocationState.initState` (L2701) | Streams single order doc for instant status badge & live rider map pin |

---

## 3. `RuvoRingService` & Push Notification Triggers

### 3.1 Trigger Matrix

| Event | Backend Push (`backend/app/services/fcm_push.py`) | Android Native (`RuvoFirebaseMessagingService.kt` + `RuvoRingService.kt`) | Flutter Foreground (`ruvo_firebase.dart`, `main.dart`, `food_marketplace.dart`) |
|---|---|---|---|
| **New Order (Rider)** | `notify_new_order` → **data-only** high-priority Android FCM (`type: "new_order"`, `order_id`, `title`, `body`) + APNs alert + Web Push. Targets `driver_tokens` or topic `ruvo_driver_{driver_id}` / `ruvo_all_riders`. | `onMessageReceived` (L16) → `ringRole = "driver"`, `dedupKey = "driver_${orderId}_"`. Starts `RuvoRingService` foreground service (`mediaPlayback`, channel `ruvo_ring_alert_v2`, `USAGE_ALARM` PCM `AudioTrack`, WakeLock, "Stop ring" button). | 1) `RuvoFirebase.initialize` `onMessage` (L168) calls `RuvoRing.playIfEnabled('driver', dedupKey: 'driver_${oid}_')` (skips duplicate local alert on Android).<br>2) `main.dart:_fetchDashboardOrders` (L2967) calls `RuvoRing.playIfEnabled('driver', dedupKey: 'driver_${freshId}_')` + `RuvoFirebase.showLocalAlert`. |
| **Order `picked_up` / `delivered` (Customer)** | `notify_order_status` → **data-only** high-priority Android FCM (`type: "order_status"`, `order_id`, `status`) + APNs alert + Web Push. Targets `customer_tokens` or topic `ruvo_customer_{customer_id}`. | `onMessageReceived` (L17) → `ringRole = "customer"` for `picked_up` \| `delivered` \| `arrived`*, `dedupKey = "customer_${orderId}_$status"`. Starts `RuvoRingService`. | 1) `RuvoFirebase.initialize` `onMessage` (L175) calls `RuvoRing.playIfEnabled('customer', dedupKey: 'customer_${oid}_$msgStatus')`.<br>2) `food_marketplace.dart:_syncLiveOrderListeners` (L4743) calls `RuvoRing.playIfEnabled('customer', dedupKey: 'customer_${id}_$status')` + `RuvoFirebase.showLocalAlert`. |
| **Order `accepted` / `ready` / `cancelled` (Customer)** | `notify_order_status` → standard FCM `Notification` + `AndroidConfig(channel_id="ruvo_orders_high")` + APNs alert + Web Push. | System tray notification on `ruvo_orders_high` (no loud ring). | `RuvoFirebase.onMessage` posts `showLocalAlert`; `_syncLiveOrderListeners` posts `showLocalAlert`. |
| **Sold-Out / Issue Alert (Customer)** | `notify_order_issue` → standard FCM `Notification` (`type: "order_issue"`, `order_id`, `status`) + APNs + Web Push. | System tray notification on `ruvo_orders_high`. | `RuvoFirebase.onMessage` posts `showLocalAlert(id: oid + 50000)`. |

### 3.2 Stop-Ring & MethodChannel Hooks
- **MethodChannel `ruvo/notify`** (`MainActivity.kt:43-77`, `ruvo_ring.dart:29`, `ruvo_firebase.dart:61`):
  - `show` → `RuvoRingEngine.showNotification` (channel `ruvo_orders_high`)
  - `playRing` → `RuvoRingEngine.shouldTrigger(dedupKey)` (25s window) → `RuvoRingService.stop` → `RuvoRingEngine.play`
  - `stopRing` → `RuvoRingService.stop` (called on rider Accept/Deliver/Bulk/Unavailable in `main.dart:3071, 3145, 3238`, and on ring preview stop)
  - `syncRingPrefs` → `RuvoRingEngine.savePrefs` (syncs `enabled`, `style`, `durationSec` to Android `SharedPreferences` `ruvo_ring_prefs` for background/killed-app FCM)
- **Native Stop Triggers:** `MainActivity.onCreate` / `onNewIntent` / `onResume` (when launched from notification with `ruvo_stop_ring = true`), `MainActivity.onDestroy`, and `RuvoStopRingReceiver` (`ACTION_STOP_RING` from notification action or swipe-dismiss).
- **Web Ring:** `ruvo_ring_web_impl.dart` via conditional import when `kIsWeb`.

---

## 4. Verified Bugs & Schema Mismatches (Flutter ↔ FastAPI ↔ `firestore.rules`)

| # | Severity | Area | Exact Location | Bug / Mismatch Description |
|---|---|---|---|---|
| **1** | **High (Fixed)** | FastAPI ↔ Flutter ↔ Firestore | `backend/app/api/food.py:522-533` & `food_marketplace.dart:5748-5788` | **`driver_id` in `order_response()`:** Fixed — `order_response()` now always includes `driver_id`, and `_changePendingOrder` preserves it for `publishOrderLive()` and `pingRiderNewOrder()`. |
| **2** | **High (Fixed)** | Flutter ↔ Firestore | `ruvo_firebase.dart:576-592` & `driver_marketplace.dart:2563-2581` | **GPS teardown status regression:** Fixed — `_disableAfter()` now calls `RuvoFirebase.clearOrderLocation(orderId)` to clear only `driver_lat`/`driver_lng` without touching `status`. |
| **3** | **High (Fixed)** | Flutter ↔ FastAPI ↔ Firestore | `food.py:723-774`, `ruvo_web.py:125`, `food_marketplace.dart:239-299, 3560-3648` | **Stale Firestore `live_riders.status` vs cutoffs/`return_at`:** Fixed — `/api/food/menu` includes `availability_updated_at`, `_mergeLiveRiders` and checkout enforce passed cutoffs & expired `return_at`, and `ruvo_web.py` `latest_build` is synced to `2080`. |
| **4** | **Medium** | Flutter ↔ `firestore.rules` | `food_marketplace.dart:5770, 4830` vs `firestore.rules:176-183` | **Invalid `'updated'` status sent to `publishOrderLive`:** On pending order edit, `_changePendingOrder` passes `status: 'updated'`, which is not in `firestore.rules` `live_orders` enum (`pending`, `accepted`, `ready`, `picked_up`, `delivered`, `cancelled`). `RuvoFirebase.publishOrderLive` silently coerces it to `'pending'`, making the `liveStatus != 'updated'` check dead code. |
| **5** | **Medium (Fixed)** | Flutter ↔ `firestore.rules` | `ruvo_firebase.dart:439-456` | **`pingMenuUpdated` fallback:** Fixed — removed the `ref.set({'status': 'available'})` fallback so menu edits never flip an offline/busy/break rider online. |
| **6** | **Medium (Fixed)** | Flutter ↔ FastAPI | `driver_marketplace.dart:2034-2043` vs `backend/app/api/food.py:262-272` | **Dish name delimiter mismatch:** Fixed — `_DriverDishEditor._formatDishName` now formats categorized/multi-portion dishes with `" · "` matching `preview_dinner()`. |
| **7** | **Medium (Fixed)** | FastAPI ↔ Flutter | `driver_marketplace.dart:3878-3912` vs `backend/app/api/food.py:1107` | **Menu scan vs bulk save item cap (150 vs 100):** Fixed — `_DriverPasteMenuScreenState._saveAll` chunks `/api/food/driver/menu/bulk` into batches of `<= 100` items. |
| **8** | **Medium (Fixed)** | Flutter ↔ Android Kotlin ↔ FastAPI | `food_marketplace.dart:4868-4895`, `main.dart:2966-2983`, `ruvo_firebase.dart:143-180`, `RuvoFirebaseMessagingService.kt:17`, `fcm_push.py:101-103` | **Overlapping Android ring alerts & phantom `'arrived'` status:** Fixed — removed `'arrived'` across backend/Kotlin/Flutter and suppressed duplicate Android `showLocalAlert` notifications over `RuvoRingService`. |
| **9** | **Medium** | Flutter ↔ Firestore | `main.dart:5200-5229, 3181` | **Missing/inaccurate Firestore sync in rider order helpers:** (a) Standalone `FoodOrderListScreen.updateOrder()` (`main.dart:5200`) updates `/api/food/driver/orders/$id/status` without calling `RuvoFirebase.publishOrderLive()` or `RuvoRing.stop()`; (b) `_bulkUpdateOrders()` (`main.dart:3181`) maps `status == 'start_delivery' ? 'picked_up' : 'delivered'`, which would publish `'delivered'` if ever called for `'accepted'` or `'ready'`. |
| **10** | **Low** | FastAPI ↔ Flutter ↔ `firestore.rules` | `backend/app/services/sessions.py:162, 171`, `backend/app/api/food.py:742`, `main.dart:2583-2588` | **Backend-only `'logged_out'` rider status:** `revoke_session` writes `status = 'logged_out'` in Postgres (not in `AvailabilityUpdate` or `firestore.rules`). `AvailabilityController.loadFromServer` has no `'logged_out'` branch and defaults it to `DriverStatus.available` if ever fetched by a concurrent session. |
| **11** | **Low** | FastAPI ↔ Flutter | `backend/app/schemas/auth.py:29,81,105,125`, `backend/app/api/food.py:821-973, 1830-1866`, `main.dart:230, 744-758`, `seller_driver_access.dart` | **Legacy `seller` role & "kitchen" copy still present:** Production roles are Customer and Rider only, yet auth schemas still allow `role: "seller"`, `FoodSellerScreen` / `SellerDriverAccessScreen` / `/api/food/seller/*` remain wired, and backend error/push copy still mentions "kitchen". |
