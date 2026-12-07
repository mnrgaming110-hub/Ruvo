# RUVO Bug & Regression Ledger (Mandatory Read Before Every Edit)
Antigravity MUST read this ledger before modifying code and append a new entry for every bug fixed.

| Date | Area | Bug / Root Cause | Permanent Fix & Regression Guard |
| :--- | :--- | :--- | :--- |
| 2026-12-06 | Web / Backend (`ruvo_web.py`) | Stale Flutter web bundle (`41d404ab30`) in `backend/app/ruvo_web/` and wrong `<base href="/">` broke `/app/order/` & `/app/rider/` assets. | Build Flutter Web with `--base-href=/app/`, copy `build/web/` into `backend/app/ruvo_web/`, and verify `web_version` in `/api/app/version`. |
| 2026-12-06 | Menu Images (`food.py`, `static/dishes/`) | External Flickr/Wikimedia dish photo URLs returned HTTP 404. | Self-host all dish images under `backend/static/dishes/` and auto-heal broken external URLs in PostgreSQL on `/api/food/menu`. |
| 2026-12-07 | Security (`auth.py`, `security.py`) | Spoofable `X-Forwarded-For` bypassed per-IP OTP rate limits; naive UTC datetime caused 401 `TypeError` on SQLite sessions. | Trust forwarding headers only from RFC1918/loopback/ULA proxies (`_is_trusted_proxy`); normalize `expires_at` to UTC; covered by `pytest`. |
| 2026-12-07 | Mobile / AI Scan (`driver_marketplace.dart`, `marketplace_device.dart`, `main.dart`, `menu_scan.py`) | Uncompressed 3–8 MB camera photos + short HTTP timeout caused `"Could not scan the price list. RUVO took too long to respond."` | Downscale scan photos to max `1280px` (JPEG 80) in Flutter & FastAPI (`_prepare_scan_photo`), use `60s` client / `45.0s` OpenAI timeout (`504` on timeout), and cover in `test_audit_fixes.py` (shipped in build `2082`). |
| 2026-12-07 | Deploy / Docker (`backend/.dockerignore`) | Allowlist `.dockerignore` (`**`) omitted `!static/` and `!static/**`, causing Deplexo `COPY static ./static` build failures (`"/static": not found`) and leaving staging stuck on old build. | Added `!static/` and `!static/**` to `backend/.dockerignore` and repacked `RUVO-2082-release.zip`. |
