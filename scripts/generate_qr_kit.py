"""RUVO Offline-to-Online Marketing Kit Generator (A4 Counter Poster + 12 Parcel QR Stickers).

Creates a self-contained, print-ready 2-page A4 HTML file for any RUVO rider's
personal storefront link (`https://ruvo-test.hostless.app/app/order/?rider=<id>`):
  - Page 1: High-contrast A4 Shop / Hotel Counter Poster
  - Page 2: 12 Cut-Out Food Parcel QR Stickers (for 1 A4 sticker sheet)

Open the generated HTML file in Chrome/Edge and press Ctrl+P -> Save as PDF or Print.

Usage:
    python3 scripts/generate_qr_kit.py --rider-id 13 --name "Husnyyyy" --deal "Tonight's Hot Deals · Rs. 30-90 OFF"
"""

from __future__ import annotations

import argparse
import base64
import html
import re
import urllib.parse
import urllib.request
from pathlib import Path


DEFAULT_BASE_URL = "https://ruvo-test.hostless.app/app/order/"
ROOT_DIR = Path(__file__).resolve().parent.parent


def build_rider_link(rider_id: int, base_url: str = DEFAULT_BASE_URL) -> str:
    base = base_url.rstrip("/") + "/"
    return f"{base}?rider={rider_id}"


def fetch_qr_data_uri(target_url: str, size: int = 420) -> str:
    """Fetch a crisp QR PNG once and embed as base64 data URI for 100% offline printing."""
    qr_endpoint = (
        "https://api.qrserver.com/v1/create-qr-code/"
        f"?size={size}x{size}&margin=2&ecc=M&format=png&data={urllib.parse.quote(target_url, safe='')}"
    )
    try:
        req = urllib.request.Request(qr_endpoint, headers={"User-Agent": "RUVO-QRKit/1.0"})
        with urllib.request.urlopen(req, timeout=12) as resp:
            raw = resp.read()
        if raw.startswith(b"\x89PNG"):
            b64 = base64.b64encode(raw).decode("ascii")
            return f"data:image/png;base64,{b64}"
    except Exception:
        pass
    return qr_endpoint


def render_kit_html(
    *,
    rider_id: int,
    rider_name: str,
    deal_hook: str,
    order_url: str,
    qr_src: str,
) -> str:
    safe_name = html.escape(rider_name.strip() or f"Rider #{rider_id}")
    safe_deal = html.escape(deal_hook.strip() or "Live Food Photos & Tonight's Hot Deals")
    safe_url = html.escape(order_url)
    short_url = html.escape(order_url.replace("https://", ""))

    sticker_card = f"""
      <div class="sticker">
        <div class="st-top">
          <span class="st-brand">RUVO.</span>
          <span class="st-pill">NO APP NEEDED</span>
        </div>
        <div class="st-body">
          <img class="st-qr" src="{qr_src}" alt="QR Code" />
          <div class="st-copy">
            <div class="st-title">Skip WhatsApp Wait!</div>
            <div class="st-sub">{safe_name}'s Live Menu</div>
            <div class="st-deal">{safe_deal}</div>
            <div class="st-meta">Cash on Delivery · Live GPS</div>
          </div>
        </div>
      </div>
    """
    stickers_grid = "\n".join(sticker_card for _ in range(12))

    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<title>RUVO QR Marketing Kit — {safe_name} (#{rider_id})</title>
<style>
  @page {{ size: A4 portrait; margin: 10mm; }}
  * {{ box-sizing: border-box; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }}
  body {{ margin: 0; background: #e5e7eb; color: #111318; }}
  .toolbar {{
    position: sticky; top: 0; z-index: 10; background: #111318; color: #fff;
    padding: 12px 20px; display: flex; justify-content: space-between; align-items: center;
  }}
  .toolbar button {{
    background: #ff6900; color: #fff; border: 0; border-radius: 10px;
    padding: 10px 18px; font-weight: 800; font-size: 14px; cursor: pointer;
  }}
  .page {{
    width: 210mm; min-height: 297mm; margin: 16px auto; background: #fff;
    padding: 12mm; box-shadow: 0 10px 30px rgba(0,0,0,0.15); page-break-after: always;
  }}
  /* Page 1: Counter Poster */
  .poster {{
    background: #111318; color: #fff; border-radius: 22px; padding: 18mm 14mm;
    text-align: center; height: 270mm; display: flex; flex-direction: column;
    justify-content: space-between; border: 4px solid #ff6900;
  }}
  .brand {{ font-size: 44px; font-weight: 900; letter-spacing: -1px; }}
  .brand span {{ color: #ff6900; }}
  .badge {{
    display: inline-block; background: #ff6900; color: #fff; font-weight: 800;
    font-size: 16px; padding: 8px 20px; border-radius: 999px; margin-top: 10px;
  }}
  .headline {{ font-size: 38px; font-weight: 900; line-height: 1.15; margin: 14px 0 8px; }}
  .subhead {{ font-size: 20px; color: #fbbf24; font-weight: 700; margin-bottom: 14px; }}
  .qr-box {{
    background: #fff; border-radius: 24px; padding: 16px; display: inline-block;
    margin: 0 auto; box-shadow: 0 12px 32px rgba(255,105,0,0.28);
  }}
  .qr-box img {{ width: 92mm; height: 92mm; display: block; }}
  .steps {{
    display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px;
    margin-top: 16px; text-align: center;
  }}
  .step {{
    background: rgba(255,255,255,0.08); border-radius: 14px; padding: 12px 8px;
    font-size: 14px; font-weight: 700;
  }}
  .step strong {{ display: block; color: #ff6900; font-size: 18px; margin-bottom: 4px; }}
  .url-bar {{
    background: rgba(255,255,255,0.1); border-radius: 12px; padding: 10px 14px;
    font-size: 13px; color: #e2e8f0; word-break: break-all; margin-top: 12px;
  }}
  /* Page 2: 12 Parcel Stickers */
  .sticker-header {{ font-size: 13px; color: #475569; margin-bottom: 6mm; font-weight: 700; }}
  .grid {{
    display: grid; grid-template-columns: repeat(2, 1fr); gap: 5mm;
  }}
  .sticker {{
    border: 1.5px dashed #94a3b8; border-radius: 12px; padding: 3.5mm;
    background: #111318; color: #fff; height: 41mm; display: flex; flex-direction: column;
    justify-content: space-between;
  }}
  .st-top {{ display: flex; justify-content: space-between; align-items: center; }}
  .st-brand {{ font-weight: 900; font-size: 14px; color: #ff6900; }}
  .st-pill {{
    background: #ff6900; color: #fff; font-size: 8.5px; font-weight: 800;
    padding: 2px 7px; border-radius: 999px;
  }}
  .st-body {{ display: flex; align-items: center; gap: 3.5mm; }}
  .st-qr {{
    width: 26mm; height: 26mm; background: #fff; padding: 1.5mm;
    border-radius: 8px; flex-shrink: 0;
  }}
  .st-title {{ font-size: 13px; font-weight: 900; line-height: 1.15; }}
  .st-sub {{ font-size: 10.5px; color: #cbd5e1; font-weight: 700; margin-top: 2px; }}
  .st-deal {{ font-size: 10px; color: #fbbf24; font-weight: 800; margin-top: 3px; }}
  .st-meta {{ font-size: 9px; color: #94a3b8; margin-top: 3px; }}
  @media print {{
    body {{ background: #fff; }}
    .toolbar {{ display: none; }}
    .page {{ margin: 0; box-shadow: none; width: auto; min-height: auto; padding: 0; }}
    * {{ -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }}
  }}
</style>
</head>
<body>
  <div class="toolbar">
    <div><strong>RUVO Print Kit</strong> — {safe_name} (<code>{safe_url}</code>)</div>
    <button onclick="window.print()">Print / Save PDF (A4)</button>
  </div>

  <div class="page">
    <div class="poster">
      <div>
        <div class="brand">RUVO<span>.</span></div>
        <div class="badge">SCAN TO ORDER — NO APP DOWNLOAD</div>
        <div class="headline">{safe_name}'s<br/>Live Food Menu</div>
        <div class="subhead">{safe_deal}</div>
      </div>

      <div class="qr-box">
        <img src="{qr_src}" alt="Scan to open {safe_name}'s RUVO Menu" />
      </div>

      <div>
        <div class="steps">
          <div class="step"><strong>1. Scan</strong>Open live menu with real photos</div>
          <div class="step"><strong>2. Tap</strong>Pick dishes &amp; Hot Deals in 15s</div>
          <div class="step"><strong>3. Cash</strong>Fast delivery · Cash on Delivery</div>
        </div>
        <div class="url-bar">{short_url}</div>
      </div>
    </div>
  </div>

  <div class="page">
    <div class="sticker-header">
      RUVO Parcel QR Stickers (12 per A4 sheet) — Cut along dashed lines &amp; stick 1 on every food parcel for {safe_name}
    </div>
    <div class="grid">
      {stickers_grid}
    </div>
  </div>
</body>
</html>
"""


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate printable RUVO QR Marketing Kit for a rider")
    parser.add_argument("--rider-id", type=int, required=True, help="Rider user ID (e.g. 5 or 13)")
    parser.add_argument("--name", required=True, help="Rider or kitchen display name")
    parser.add_argument(
        "--deal",
        default="Today's Hot Deals · Breakfast, Lunch & Dinner",
        help="Short promotional hook shown on poster and stickers",
    )
    parser.add_argument("--base-url", default=DEFAULT_BASE_URL, help="Customer web app base URL")
    parser.add_argument("--out", default="", help="Optional output HTML path")
    args = parser.parse_args()

    order_url = build_rider_link(args.rider_id, args.base_url)
    qr_src = fetch_qr_data_uri(order_url)
    doc = render_kit_html(
        rider_id=args.rider_id,
        rider_name=args.name,
        deal_hook=args.deal,
        order_url=order_url,
        qr_src=qr_src,
    )

    if args.out:
        out_path = Path(args.out)
    else:
        slug = re.sub(r"[^A-Za-z0-9]+", "_", args.name).strip("_") or "Rider"
        out_path = ROOT_DIR / "releases" / f"ruvo_qr_kit_{slug}_{args.rider_id}.html"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(doc, encoding="utf-8")
    print(f"GENERATED: {out_path} -> {order_url}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
