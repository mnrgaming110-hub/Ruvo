---
name: ruvo-auto-fix
description: Automatically audit, fix root causes and connected edge cases across Ruvo's Flutter app, FastAPI backend, Firestore/Supabase, and RuvoRing/FCM notifications, then verify tests/analyze.
---

# Ruvo Autonomous Audit, Fix & Verify Loop

Execute the following phases automatically from start to finish without pausing for intermediate confirmations:

## Phase 1: Full-Flow Inspection
Inspect Ruvo's end-to-end Cart, Checkout, Order Placement, Kitchen/Rider Ring Alert (`ruvo_ring.dart` / `RuvoRingService.kt`), and Delivery Status sync across `mobile/black_delivery_app` and `backend/app`:
- Cart & pricing mismatches between Flutter client and `backend/app/api/food.py`, stale menu items, portion/add-on calculation errors, or meal cutoff bypasses.
- Duplicate order creation on slow mobile networks or rapid taps, partial writes, or stuck loading spinners on timeout/offline.
- Invalid order state transitions, stale listeners after backgrounding, race conditions between kitchen and rider updates, and broken FCM/ring triggers.
- Unhandled null/undefined crashes (unassigned rider, deleted menu items, missing coordinates) and uncleaned stream/animation controllers.

## Phase 2: Root-Cause & Sibling-Bug Resolution
- Fix all `[CRITICAL]` and `[HIGH]` root causes across every affected screen and backend endpoint cleanly using original logic—no surface band-aids.
- Preserve existing API routes, Pydantic schemas (`backend/app/schemas/`), and Firestore rules.

## Phase 3: Automated Verification
- Run `pytest` in `backend` and `flutter analyze` in `mobile/black_delivery_app`.
- Fix any failures until checks pass cleanly, then output a concise summary of: (1) root causes fixed, (2) future edge cases prevented across connected screens, and (3) verification status.
