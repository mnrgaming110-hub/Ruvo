# Delivery Platform

- Start with the database contract and shared repository APIs. Flutter widgets may read Riverpod providers and call repository methods. Keep all Supabase queries outside widgets.
- Use Riverpod for state and GoRouter for navigation. Use const constructors wherever possible.
- Page lists in batches of 15, with stable sorting and a load-more control.
- Keep service credentials out of Flutter and Git. Review RLS and RPC privileges whenever a database contract changes.
- After each task run `flutter analyze` in each affected package and `bash qa_agent/run_uber_benchmark.sh` from this directory. Report checks skipped due to missing devices, credentials or environment. Device performance measurements require profile mode on real hardware.

## Ruvo Autonomous Engineering & Root-Cause Rules (Synced from `GEMINI.md`)

### Core Execution Loop (Run Automatically Without Pausing)
1. **End-to-End Trace:** Trace the full data path across Flutter UI/state -> FastAPI endpoints -> Firestore/Supabase queries -> FCM/RuvoRing notifications before editing any file.
2. **Root-Cause + Future Edge-Case Fix:** Fix the underlying root cause AND every connected screen, role (customer, kitchen, rider), or edge case (slow network, double-tap, null/undefined fields, app background/reload) where the same bug pattern can happen. Never patch only the single symptom mentioned.
3. **Clean, Original Code:** Write minimal, original, purpose-built logic. Do not copy-paste stale patterns from other files, and keep existing routes, API schemas, and Firestore/Supabase contracts intact.
4. **Mandatory Self-Verification Gate:** After applying edits, automatically run `flutter analyze` / `flutter test` in affected Flutter packages and `pytest` in `backend` (for touched modules). Fix any error immediately before finishing.

### Safety & Verification Discipline (Permanent Rule)
- **Safety Git Commit Before Every Task:** Before making code edits for any task, create a safety git commit of the current working tree (excluding secrets such as `.env`, `key.properties`, `*.jks`, `GoogleService-Info.plist`, and service-account JSON files) so every change can be cleanly rolled back.
- **Post-Edit Verification:** After every edit, run `pytest` (in `backend`) and `flutter analyze` (in affected Flutter packages) and fix any failures before finishing.

### Ruvo Food Delivery Invariants (Never Break These)
- **Order Lifecycle:** State transitions (`placed -> accepted -> preparing -> picked_up -> delivered / cancelled`) must validate current state, prevent duplicate orders on double-taps/retries, and sync cleanly across customer, kitchen, and rider views + `RuvoRingService`.
- **Cart & Pricing:** Recalculate item totals, portion sizes, add-ons, delivery fees, and meal cutoffs on the backend (`backend/app/api/food.py`)—never trust stale client cart prices.
- **Resilience:** Handle loading, empty, timeout, and offline states gracefully without crashes or stuck spinners.
