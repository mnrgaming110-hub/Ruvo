from hashlib import sha256
import html as html_escape
import os
from pathlib import Path

from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, RedirectResponse, Response
from sqlalchemy import func, select
from starlette.staticfiles import StaticFiles

from app.config import settings
from app.database import SessionLocal
from app.models.food import DriverCatalogGrant, FoodItem
from app.models.food_deleted import DeletedFoodItem
from app.models.user import User
from app.services.web_push import public_key

WEB_ROOT = Path(__file__).resolve().parent.parent / "ruvo_web"
STATIC_ROOT = Path(__file__).resolve().parent.parent.parent / "static"
ROLES = {"order": "RUVO Order", "rider": "RUVO Rider"}
NO_STORE_HEADERS = {
    "Cache-Control": "no-store, no-cache, must-revalidate, max-age=0",
    "Pragma": "no-cache",
}


def _public_origin() -> str:
    return settings.public_base_url


def _env_int(name: str, default: int) -> int:
    raw = (os.getenv(name) or "").strip()
    try:
        return int(raw) if raw else default
    except ValueError:
        return default


def compute_web_build_version(web_root: Path = WEB_ROOT) -> str:
    """Derive a deterministic cache-busting tag from all core Web PWA entry assets."""
    hasher = sha256()
    found = False
    for rel in ("main.dart.js", "index.html", "flutter_bootstrap.js", "ruvo-push.js"):
        asset = web_root / rel
        if asset.is_file():
            found = True
            hasher.update(rel.encode("utf-8"))
            with asset.open("rb") as fh:
                for chunk in iter(lambda: fh.read(65536), b""):
                    hasher.update(chunk)
    return hasher.hexdigest()[:10] if found else "dev"


def rewrite_bootstrap_js(js: str, build_ver: str) -> str:
    return js.replace('"mainJsPath":"main.dart.js"', f'"mainJsPath":"main.dart.js?v={build_ver}"')


def build_auto_update_script(build_ver: str) -> str:
    """Silent PWA auto-updater: checks /app/version.json on data-online & tab resume."""
    return (
        "<script>"
        f"(function(){{var v='{build_ver}',busy=false,last=0;"
        "function check(){if(busy||!navigator.onLine)return;"
        "var now=Date.now();if(now-last<15000)return;last=now;busy=true;"
        "fetch('/app/version.json?t='+now,{cache:'no-store'})"
        ".then(function(r){return r.ok?r.json():null;})"
        ".then(function(d){if(d&&d.version&&d.version!==v){"
        "var tasks=[];"
        "if('caches'in window){tasks.push(caches.keys().then(function(ks){"
        "return Promise.all(ks.map(function(k){return caches.delete(k);}));}));}"
        "if('serviceWorker'in navigator){tasks.push(navigator.serviceWorker.getRegistrations().then(function(regs){"
        "return Promise.all(regs.filter(function(r){var u=(r.active||r.waiting||r.installing||{}).scriptURL||'';"
        "return u.indexOf('flutter_service_worker.js')!==-1;}).map(function(r){return r.unregister();}));}));}"
        "Promise.all(tasks).finally(function(){window.location.reload();});}})"
        ".catch(function(){}).finally(function(){busy=false;});}"
        "window.addEventListener('online',check);"
        "document.addEventListener('visibilitychange',function(){"
        "if(document.visibilityState==='visible')check();});"
        "setInterval(check,300000);"
        "})();"
        "</script>"
    )


def _lookup_driver_preview(driver_id: int) -> tuple[str, int] | None:
    """Return (driver_name, available_dish_count) for Open Graph link previews."""
    if driver_id <= 0:
        return None
    try:
        with SessionLocal() as db:
            driver = db.scalar(
                select(User).where(
                    User.id == driver_id,
                    User.role == "driver",
                    User.is_active.is_(True),
                    User.is_phone_verified.is_(True),
                )
            )
            if driver is None:
                return None
            seller_ids = select(DriverCatalogGrant.seller_id).where(
                DriverCatalogGrant.driver_id == driver_id
            )
            deleted_ids = select(DeletedFoodItem.item_id)
            item_names = db.scalars(
                select(FoodItem.name).where(
                    FoodItem.seller_id.in_(seller_ids),
                    FoodItem.available.is_(True),
                    FoodItem.id.notin_(deleted_ids),
                )
            ).all()
            # Count distinct grouped dishes (not raw Normal/Full portion rows)
            # so the WhatsApp OG preview matches the Rider app share message.
            distinct_dishes: set[str] = set()
            for raw_name in item_names:
                parts = [p.strip() for p in (raw_name or "").split(" \u00b7 ") if p.strip()]
                base = parts[1] if len(parts) >= 2 else (parts[0] if parts else "")
                if base:
                    distinct_dishes.add(base.lower())
            dish_count = len(distinct_dishes)
            return driver.full_name.strip() or "RUVO Rider", dish_count
    except Exception:
        return None


def _ga4_snippet() -> str:
    gid = (settings.ga_measurement_id or os.getenv("RUVO_GA_MEASUREMENT_ID", "")).strip()
    if not gid or not gid.replace("-", "").isalnum():
        return ""
    safe = html_escape.escape(gid, quote=True)
    return (
        f'<script async src="https://www.googletagmanager.com/gtag/js?id={safe}"></script>'
        f"<script>window.dataLayer=window.dataLayer||[];function gtag(){{dataLayer.push(arguments);}}"
        f"gtag('js',new Date());gtag('config','{safe}');</script>"
    )


def _analytics_beacon_script(role: str) -> str:
    safe_role = html_escape.escape(role, quote=True)
    return (
        "<script>(function(){try{"
        "var q=new URLSearchParams(location.search);"
        "var did=parseInt(q.get('driver_id')||q.get('rider')||'',10);"
        f"var p={{event_name:'page_view',role:'{safe_role}',path:location.pathname.slice(0,160)}};"
        "if(did>0)p.driver_id=did;"
        "var b=new Blob([JSON.stringify(p)],{type:'application/json'});"
        "if(navigator.sendBeacon){navigator.sendBeacon('/api/analytics/event',b);}"
        "else{fetch('/api/analytics/event',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(p),keepalive:true}).catch(function(){});}"
        "}catch(_){}})();</script>"
    )


def _support_links_html() -> str:
    wa_raw = (settings.support_whatsapp or os.getenv("RUVO_SUPPORT_WHATSAPP", "")).strip()
    wa_digits = "".join(ch for ch in wa_raw if ch.isdigit())
    email = (settings.support_email or os.getenv("RUVO_SUPPORT_EMAIL", "") or settings.smtp_from_email or "").strip()
    links = []
    if wa_digits:
        links.append(
            f'<a href="https://wa.me/{wa_digits}?text=Hi%20RUVO%20Support" target="_blank" rel="noopener">WhatsApp Support</a>'
        )
    if email:
        safe_email = html_escape.escape(email, quote=True)
        links.append(f'<a href="mailto:{safe_email}">{safe_email}</a>')
    return " &middot; ".join(links)


def _render_legal_page(title: str, subtitle: str, sections: list[tuple[str, str]], path: str) -> str:
    origin = _public_origin()
    app_origin = settings.app_base_url
    support_html = _support_links_html()
    support_block = f" &middot; {support_html}" if support_html else ""
    body_sections = "".join(
        f"<section class='card'><h2>{html_escape.escape(h)}</h2><p>{html_escape.escape(p)}</p></section>"
        for h, p in sections
    )
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>{html_escape.escape(title)} — RUVO</title>
  <meta name="description" content="{html_escape.escape(subtitle)}">
  <meta name="theme-color" content="#ff6900">
  <link rel="canonical" href="{origin}{path}">
  <link rel="icon" type="image/png" href="{origin}/app/icons/ruvo-order-192.png">
  <style>
    :root{{--orange:#ff6900;--bg:#fffefc;--ink:#202124;--muted:#5f6368;--border:#f0e8e0}}
    *{{box-sizing:border-box}}
    body{{margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;background:var(--bg);color:var(--ink);line-height:1.6}}
    .wrap{{max-width:780px;margin:0 auto;padding:28px 20px 64px}}
    header{{display:flex;align-items:center;justify-content:space-between;margin-bottom:28px}}
    .brand{{display:flex;align-items:center;gap:10px;font-weight:800;font-size:20px;text-decoration:none;color:var(--ink)}}
    .badge{{width:36px;height:36px;border-radius:10px;background:var(--orange);display:grid;place-items:center;color:#fff;font-size:18px}}
    h1{{font-size:32px;margin:0 0 8px}}
    .sub{{color:var(--muted);margin:0 0 24px}}
    .card{{background:#fff;border:1px solid var(--border);border-radius:18px;padding:18px 20px;margin-bottom:14px}}
    .card h2{{margin:0 0 6px;font-size:17px}}
    .card p{{margin:0;color:var(--muted);font-size:14px}}
    footer{{margin-top:40px;padding-top:18px;border-top:1px solid var(--border);font-size:13px;color:var(--muted)}}
    footer a{{color:var(--muted);text-decoration:none}}
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <a class="brand" href="/"><span class="badge">&#9889;</span>RUVO</a>
      <a href="{app_origin}/app/order/" style="color:#ff6900;font-weight:700;text-decoration:none">Order Food &rarr;</a>
    </header>
    <h1>{html_escape.escape(title)}</h1>
    <p class="sub">{html_escape.escape(subtitle)}</p>
    {body_sections}
    <footer>
      <a href="/">Home</a> &middot; <a href="/privacy">Privacy Policy</a> &middot; <a href="/terms">Terms of Service</a>{support_block}
    </footer>
  </div>
</body>
</html>"""


def render_privacy_html() -> str:
    return _render_legal_page(
        "Privacy Policy",
        "How RUVO collects, uses, and protects your information across RUVO Order, RUVO Rider, and the Web PWA.",
        [
            ("1. Information We Collect", "When you sign in to RUVO, we collect your name, phone number, and email address for OTP authentication and order coordination. When you place a delivery order, we collect your delivery address and optional GPS coordinates so your rider can reach you."),
            ("2. Payments & Cash on Delivery", "RUVO supports Cash on Delivery (COD). We do not collect or store credit card, debit card, or banking credentials."),
            ("3. Push Notifications & Location", "We store Firebase Cloud Messaging (FCM) and Web Push tokens solely to send real-time order alerts and delivery status updates. Rider GPS location is used only during active deliveries and availability tracking."),
            ("4. Analytics & Security", "We record privacy-safe, non-PII product events (such as page views and menu searches) to improve app speed and reliability. Sessions use encrypted tokens and HTTPS transport."),
            ("5. Data Deletion & Contact", "You may request deletion of your RUVO account and order history at any time by contacting RUVO Support via the link in the footer."),
        ],
        "/privacy",
    )


def render_terms_html() -> str:
    return _render_legal_page(
        "Terms of Service",
        "Simple, transparent rules for customers and local riders using the RUVO food delivery platform.",
        [
            ("1. Platform Role", "RUVO connects local customers with independent local riders who prepare or pick up and deliver freshly cooked meals. Each rider manages their own live menu, pricing, and availability."),
            ("2. Orders & Cash on Delivery", "Customers agree to provide an accurate delivery address and phone number and to pay the confirmed order total in cash upon delivery. Repeated fake or uncollected orders may result in account suspension."),
            ("3. Rider Responsibilities", "Riders agree to keep dish prices, availability, and meal cutoffs accurate, fulfill accepted orders promptly, and settle weekly platform commissions cleanly."),
            ("4. Service Availability", "RUVO strives for 24/7 uptime and fast local delivery, though menu availability and delivery times depend on active local riders in your area."),
            ("5. Updates & Support", "We may update these terms as RUVO grows. Continued use of RUVO constitutes acceptance of the latest terms."),
        ],
        "/terms",
    )


def render_landing_html() -> str:
    origin = _public_origin()
    app_origin = settings.app_base_url
    order_url = f"{app_origin}/app/order/"
    rider_url = f"{app_origin}/app/rider/"
    og_image = f"{origin}/static/og-banner.png"
    title = "RUVO — Fresh Local Food, Delivered Fast"
    desc = "Browse real dish photos & live local rider menus. Order in 15 seconds with Cash on Delivery."
    ga4 = _ga4_snippet()
    beacon = _analytics_beacon_script("landing")
    gsc_token = (settings.google_site_verification or os.getenv("GOOGLE_SITE_VERIFICATION", "")).strip()
    gsc_meta = (
        f'<meta name="google-site-verification" content="{html_escape.escape(gsc_token, quote=True)}">'
        if gsc_token
        else ""
    )
    return f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>{title}</title>
  <meta name="description" content="{desc}">
  <meta name="theme-color" content="#ff6900">
  {gsc_meta}
  <link rel="canonical" href="{origin}/">
  <link rel="icon" type="image/png" href="{origin}/app/icons/ruvo-order-192.png">
  <meta property="og:type" content="website">
  <meta property="og:site_name" content="RUVO">
  <meta property="og:url" content="{origin}/">
  <meta property="og:title" content="{title}">
  <meta property="og:description" content="{desc}">
  <meta property="og:image" content="{og_image}">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="RUVO fresh local food delivery">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="twitter:title" content="{title}">
  <meta name="twitter:description" content="{desc}">
  <meta name="twitter:image" content="{og_image}">
  <script type="application/ld+json">{{"@context":"https://schema.org","@type":"SoftwareApplication","name":"RUVO","applicationCategory":"FoodDeliveryApplication","operatingSystem":"Web, Android, iOS","url":"{origin}/","offers":{{"@type":"Offer","price":"0","priceCurrency":"LKR"}}}}</script>
  <script type="application/ld+json">{{"@context":"https://schema.org","@type":"FAQPage","mainEntity":[{{"@type":"Question","name":"What is RUVO?","acceptedAnswer":{{"@type":"Answer","text":"RUVO is a local Sri Lankan food delivery platform connecting customers directly with verified local riders serving fresh Kotthu, Parotta, Fried Rice, Curries, and Short Eats."}}}},{{"@type":"Question","name":"How do I order food on RUVO?","acceptedAnswer":{{"@type":"Answer","text":"Open RUVO Order at {order_url}, browse live rider menus with real dish photos, add items to your cart, and confirm with your address or GPS pin in 15 seconds."}}}},{{"@type":"Question","name":"Does RUVO support Cash on Delivery?","acceptedAnswer":{{"@type":"Answer","text":"Yes. Every RUVO order supports Cash on Delivery (COD) with no credit or debit card required."}}}},{{"@type":"Question","name":"How do local riders join RUVO?","acceptedAnswer":{{"@type":"Answer","text":"Riders can open RUVO Rider at {rider_url}, scan or upload their menu price list, set availability, and share their personal live menu link on WhatsApp."}}}}]}}</script>
  {ga4}
  <style>
    :root{{--orange:#ff6900;--orange-dark:#ed4e00;--bg:#fffefc;--ink:#202124;--muted:#5f6368;--card:#ffffff;--border:#f0e8e0}}
    *{{box-sizing:border-box}}
    body{{margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;background:var(--bg);color:var(--ink);line-height:1.5}}
    .wrap{{max-width:1040px;margin:0 auto;padding:24px 20px 64px}}
    header{{display:flex;align-items:center;justify-content:space-between;gap:12px;margin-bottom:44px}}
    .brand{{display:flex;align-items:center;gap:10px;font-weight:800;font-size:22px;text-decoration:none;color:var(--ink)}}
    .badge{{width:40px;height:40px;border-radius:12px;background:var(--orange);display:grid;place-items:center;color:#fff;font-size:20px}}
    .nav{{display:flex;gap:10px}}
    .btn{{display:inline-flex;align-items:center;justify-content:center;gap:8px;padding:12px 20px;border-radius:999px;font-weight:700;text-decoration:none;font-size:15px;transition:transform .12s ease,background .12s ease}}
    .btn:active{{transform:scale(.98)}}
    .btn-primary{{background:var(--orange);color:#fff}}
    .btn-primary:hover{{background:var(--orange-dark)}}
    .btn-outline{{border:1.5px solid var(--border);color:var(--ink);background:#fff}}
    .hero{{display:grid;grid-template-columns:1.15fr .85fr;gap:32px;align-items:center}}
    h1{{font-size:clamp(34px,5vw,52px);line-height:1.08;margin:0 0 16px;letter-spacing:-.02em}}
    h1 span{{color:var(--orange)}}
    .lead{{font-size:18px;color:var(--muted);margin:0 0 28px;max-width:520px}}
    .actions{{display:flex;flex-wrap:wrap;gap:12px;margin-bottom:24px}}
    .pills{{display:flex;flex-wrap:wrap;gap:8px;font-size:13px;color:var(--muted)}}
    .pill{{background:#fff3e8;color:#b84700;padding:6px 12px;border-radius:999px;font-weight:600}}
    .gallery{{display:grid;grid-template-columns:1fr 1fr;gap:14px;background:#fff3e8;padding:16px;border-radius:28px;border:1px solid #ffd4b3}}
    .gallery img{{width:100%;aspect-ratio:4/3;object-fit:cover;border-radius:18px;display:block;background:#f5e6d8}}
    .steps{{display:grid;grid-template-columns:repeat(3,1fr);gap:16px;margin-top:52px}}
    .card{{background:var(--card);border:1px solid var(--border);border-radius:20px;padding:20px}}
    .card h3{{margin:0 0 6px;font-size:16px}}
    .card p{{margin:0;color:var(--muted);font-size:14px}}
    footer{{margin-top:56px;padding-top:20px;border-top:1px solid var(--border);display:flex;flex-wrap:wrap;justify-content:space-between;gap:12px;font-size:13px;color:var(--muted)}}
    footer a{{color:var(--muted);text-decoration:none}}
    @media(max-width:760px){{.hero{{grid-template-columns:1fr}}.steps{{grid-template-columns:1fr}}.nav .btn-outline{{display:none}}}}
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <a class="brand" href="/"><span class="badge">&#9889;</span>RUVO</a>
      <nav class="nav">
        <a class="btn btn-outline" href="{rider_url}" data-cta="nav_rider">RUVO Rider</a>
        <a class="btn btn-primary" href="{order_url}" data-cta="nav_order">Order Food</a>
      </nav>
    </header>
    <section class="hero">
      <div>
        <h1>Fresh Local Food, <span>Delivered Fast.</span></h1>
        <p class="lead">Browse real dish photos and live rider menus in your town. Order Kotthu, Parotta, Fried Rice &amp; Curries in 15 seconds — pay Cash on Delivery.</p>
        <div class="actions">
          <a class="btn btn-primary" href="{order_url}" data-cta="hero_order">Order Food Now &rarr;</a>
          <a class="btn btn-outline" href="{rider_url}" data-cta="hero_rider">Open Rider App</a>
        </div>
        <div class="pills">
          <span class="pill">Cash on Delivery</span>
          <span class="pill">Real Dish Photos</span>
          <span class="pill">Live Rider Menus</span>
        </div>
      </div>
      <div class="gallery">
        <img src="/static/dishes/kotthu.webp" alt="Sri Lankan Kotthu" loading="eager">
        <img src="/static/dishes/parotta.jpg" alt="Parotta and Curry" loading="eager">
        <img src="/static/dishes/chicken-curry.jpg" alt="Chicken Curry" loading="lazy">
        <img src="/static/dishes/fried-rice.jpg" alt="Fried Rice" loading="lazy">
      </div>
    </section>
    <section class="steps">
      <div class="card"><h3>1. Browse Live Menus</h3><p>See what local riders are serving right now with real dish photos and Hot Deals.</p></div>
      <div class="card"><h3>2. Order in 15 Seconds</h3><p>Add your dishes, drop your address or GPS pin, and confirm — no card required.</p></div>
      <div class="card"><h3>3. Fast Cash on Delivery</h3><p>Track your rider live and pay cash at your doorstep when your meal arrives hot.</p></div>
    </section>
    <footer>
      <span>&copy; RUVO Food Delivery</span>
      <span><a href="{order_url}">RUVO Order</a> &middot; <a href="{rider_url}">RUVO Rider</a> &middot; <a href="/privacy">Privacy</a> &middot; <a href="/terms">Terms</a> &middot; <a href="/sitemap.xml">Sitemap</a>{(" &middot; " + _support_links_html()) if _support_links_html() else ""}</span>
    </footer>
  </div>
  <script>document.querySelectorAll('[data-cta]').forEach(function(el){{el.addEventListener('click',function(){{try{{var b=new Blob([JSON.stringify({{event_name:'landing_cta_click',role:'landing',path:'/',meta:el.getAttribute('data-cta')||''}})],{{type:'application/json'}});if(navigator.sendBeacon)navigator.sendBeacon('/api/analytics/event',b);}}catch(_){{}}}});}});</script>
  {beacon}
</body>
</html>"""


def _list_active_driver_ids() -> list[int]:
    try:
        with SessionLocal() as db:
            rows = db.scalars(
                select(User.id).where(
                    User.role == "driver",
                    User.is_active.is_(True),
                    User.is_phone_verified.is_(True),
                )
            ).all()
            return [int(r) for r in rows]
    except Exception:
        return []


def build_llms_txt() -> str:
    origin = _public_origin()
    app_origin = settings.app_base_url
    return (
        "# RUVO — Local Food Delivery Platform (Sri Lanka)\n\n"
        "> RUVO connects hungry customers directly with local riders for fast Cash on Delivery meals "
        "(Kotthu, Parotta, Fried Rice, Curries, String Hoppers, and Short Eats) with real dish photos.\n\n"
        "## Core Links\n"
        f"- Landing Page: {origin}/\n"
        f"- RUVO Order (Customer Web App): {app_origin}/app/order/\n"
        f"- RUVO Rider (Rider & Menu Web App): {app_origin}/app/rider/\n"
        f"- XML Sitemap: {origin}/sitemap.xml\n\n"
        "## Key Facts\n"
        "- Payment Method: Cash on Delivery (COD), no card required.\n"
        "- Platforms: Web PWA (Android, iOS, Desktop), Android native apps (RUVO Order & RUVO Rider).\n"
        "- Ordering Flow: Browse live available riders -> pick dishes with real photos -> enter address/GPS -> pay cash on delivery.\n"
        "- Rider Flow: Sign up in RUVO Rider -> scan/upload price list -> toggle Available -> share personal WhatsApp storefront link.\n"
    )


def build_sitemap_xml() -> str:
    origin = _public_origin()
    app_origin = settings.app_base_url
    urls = [
        (f"{origin}/", "daily", "1.0"),
        (f"{app_origin}/app/order/", "hourly", "0.9"),
        (f"{app_origin}/app/rider/", "weekly", "0.8"),
        (f"{origin}/privacy", "monthly", "0.4"),
        (f"{origin}/terms", "monthly", "0.4"),
    ]
    for driver_id in _list_active_driver_ids():
        urls.append((f"{app_origin}/app/order/?driver_id={driver_id}", "hourly", "0.7"))
    items = "".join(
        f"<url><loc>{html_escape.escape(loc)}</loc><changefreq>{freq}</changefreq><priority>{prio}</priority></url>"
        for loc, freq, prio in urls
    )
    return f'<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">{items}</urlset>'


def rewrite_role_html(
    html: str,
    role: str,
    build_ver: str,
    *,
    driver_id: int | None = None,
    driver_name: str | None = None,
    dish_count: int | None = None,
) -> str:
    name = ROLES[role]
    origin = _public_origin()
    if role == "order" and driver_id and driver_name:
        safe_driver = html_escape.escape(driver_name, quote=True)
        og_title = f"{safe_driver} — Live Menu | {name}"
        if dish_count is not None and dish_count > 0:
            desc = (
                f"Browse {dish_count} available dishes from {safe_driver} with real food photos "
                "& order in 15 sec. Cash on Delivery!"
            )
        else:
            desc = f"See {safe_driver}'s live menu with real food photos & order in 15 sec. Cash on Delivery!"
        og_url = f"{origin}/app/order/?driver_id={driver_id}"
    else:
        og_title = f"{name} — Live Menu"
        desc = (
            "See real food photos, Hot Deals & order in 15 sec. Cash on Delivery!"
            if role == "order"
            else "Manage live food orders, menu & GPS deliveries with RUVO Rider."
        )
        og_url = f"{origin}/app/{role}/"
    og_image = f"{origin}/app/icons/ruvo-{role}-512.png"
    og_tags = (
        f'<meta property="og:type" content="website">'
        f'<meta property="og:site_name" content="RUVO">'
        f'<meta property="og:url" content="{og_url}">'
        f'<meta property="og:title" content="{og_title}">'
        f'<meta property="og:description" content="{desc}">'
        f'<meta property="og:image" content="{og_image}">'
        f'<meta property="og:image:width" content="512">'
        f'<meta property="og:image:height" content="512">'
        f'<meta property="og:image:alt" content="{og_title}">'
        f'<meta name="twitter:card" content="summary">'
        f'<meta name="twitter:title" content="{og_title}">'
        f'<meta name="twitter:description" content="{desc}">'
        f'<meta name="twitter:image" content="{og_image}">'
        f"{_ga4_snippet()}"
    )
    html = html.replace("<title>RUVO</title>", f"<title>{name}</title>{og_tags}")
    html = html.replace(
        'content="Order food or manage deliveries with RUVO."',
        f'content="{desc}"',
    )
    html = html.replace('apple-mobile-web-app-title" content="RUVO"', f'apple-mobile-web-app-title" content="{name}"')
    html = html.replace('href="manifest.json"', f'href="/app/{role}/manifest.json?v={build_ver}"')
    html = html.replace('href="icons/Icon-192.png"', f'href="/app/icons/ruvo-{role}-180.png"')
    html = html.replace('href="favicon.png"', f'href="/app/icons/ruvo-{role}-192.png"')
    html = html.replace('src="ruvo-push.js"', f'src="ruvo-push.js?v={build_ver}"')
    html = html.replace('src="flutter_bootstrap.js"', f'src="flutter_bootstrap.js?v={build_ver}"')
    if "</body>" in html:
        html = html.replace(
            "</body>",
            f"{build_auto_update_script(build_ver)}{_analytics_beacon_script(role)}</body>",
            1,
        )
    return html


class RuvoWebFiles(StaticFiles):
    async def get_response(self, path, scope):
        response = await super().get_response(path, scope)
        if path.startswith("icons/") or path.endswith((".png", ".jpg", ".webp", ".ttf", ".otf")):
            response.headers["Cache-Control"] = "public, max-age=86400"
        else:
            response.headers["Cache-Control"] = "no-cache"
        return response


def mount_ruvo_web(app: FastAPI) -> None:
    build_ver = compute_web_build_version(WEB_ROOT)

    @app.get("/.well-known/assetlinks.json", include_in_schema=False)
    def android_asset_links():
        raw = (
            settings.android_app_sha256_fingerprints
            or os.getenv("ANDROID_APP_SHA256_FINGERPRINTS", "")
        )
        fingerprints = [fp.strip().upper() for fp in raw.split(",") if fp.strip()]
        packages = [
            "com.blackdelivery.black_delivery_app.customer",
            "com.blackdelivery.black_delivery_app.driver",
        ]
        payload = [
            {
                "relation": ["delegate_permission/common.handle_all_urls"],
                "target": {
                    "namespace": "android_app",
                    "package_name": pkg,
                    "sha256_cert_fingerprints": fingerprints,
                },
            }
            for pkg in packages
        ]
        return JSONResponse(
            payload,
            headers={"Cache-Control": "public, max-age=3600"},
        )

    @app.get("/privacy", include_in_schema=False)
    def privacy_page():
        return HTMLResponse(
            render_privacy_html(),
            headers={"Cache-Control": "public, max-age=3600"},
        )

    @app.get("/terms", include_in_schema=False)
    def terms_page():
        return HTMLResponse(
            render_terms_html(),
            headers={"Cache-Control": "public, max-age=3600"},
        )

    @app.get("/llms.txt", include_in_schema=False)
    def llms_txt():
        return Response(
            content=build_llms_txt(),
            media_type="text/plain; charset=utf-8",
            headers={"Cache-Control": "public, max-age=3600"},
        )

    @app.get("/robots.txt", include_in_schema=False)
    def robots_txt():
        origin = _public_origin()
        body = (
            "User-agent: *\n"
            "Allow: /\n"
            "Disallow: /api/\n"
            "Disallow: /admin\n"
            "Disallow: /health\n"
            f"Sitemap: {origin}/sitemap.xml\n"
        )
        return Response(content=body, media_type="text/plain; charset=utf-8")

    @app.get("/sitemap.xml", include_in_schema=False)
    def sitemap_xml():
        return Response(
            content=build_sitemap_xml(),
            media_type="application/xml; charset=utf-8",
            headers={"Cache-Control": "public, max-age=300"},
        )

    @app.get("/static/og-banner.png", include_in_schema=False)
    def og_banner_png():
        banner = STATIC_ROOT / "og-banner.png"
        if not banner.is_file():
            raise HTTPException(404)
        return FileResponse(
            banner,
            media_type="image/png",
            headers={"Cache-Control": "public, max-age=86400"},
        )

    @app.get("/api/app/version", include_in_schema=False)
    def native_app_version():
        origin = _public_origin()
        latest_build = _env_int("RUVO_LATEST_APP_BUILD", 2082)
        min_build = _env_int("RUVO_MIN_APP_BUILD", 2059)
        return JSONResponse(
            {
                "web_version": build_ver,
                "latest_build": latest_build,
                "min_supported_build": min_build,
                "customer_apk_url": os.getenv("RUVO_CUSTOMER_APK_URL", f"{origin}/app/order/"),
                "driver_apk_url": os.getenv("RUVO_DRIVER_APK_URL", f"{origin}/app/rider/"),
            },
            headers=NO_STORE_HEADERS,
        )

    index = WEB_ROOT / "index.html"
    if not index.is_file():
        return
    bootstrap_file = WEB_ROOT / "flutter_bootstrap.js"
    raw_index = index.read_text(encoding="utf-8")
    cached_role_html = {
        r: rewrite_role_html(raw_index, r, build_ver) for r in ROLES
    }
    cached_bootstrap_js = (
        rewrite_bootstrap_js(bootstrap_file.read_text(encoding="utf-8"), build_ver)
        if bootstrap_file.is_file()
        else None
    )

    @app.get("/app", include_in_schema=False)
    @app.get("/app/", include_in_schema=False)
    def web_home():
        return RedirectResponse("/app/order/", status_code=307)

    def role_page(role: str) -> HTMLResponse:
        return HTMLResponse(cached_role_html[role], headers=NO_STORE_HEADERS)

    @app.get("/app/flutter_bootstrap.js", include_in_schema=False)
    def flutter_bootstrap_js():
        if cached_bootstrap_js is None:
            raise HTTPException(404)
        return Response(
            content=cached_bootstrap_js,
            media_type="application/javascript; charset=utf-8",
            headers=NO_STORE_HEADERS,
        )

    @app.get("/app/order/", include_in_schema=False)
    @app.get("/app/order", include_in_schema=False)
    def order_web(
        driver_id: int | None = Query(default=None, gt=0),
        rider: int | None = Query(default=None, gt=0),
    ):
        target_driver = driver_id or rider
        if target_driver is not None:
            preview = _lookup_driver_preview(target_driver)
            if preview is not None:
                d_name, d_count = preview
                return HTMLResponse(
                    rewrite_role_html(
                        raw_index,
                        "order",
                        build_ver,
                        driver_id=target_driver,
                        driver_name=d_name,
                        dish_count=d_count,
                    ),
                    headers=NO_STORE_HEADERS,
                )
        return role_page("order")

    @app.get("/app/rider/", include_in_schema=False)
    @app.get("/app/rider", include_in_schema=False)
    def rider_web():
        return role_page("rider")

    @app.get("/app/{role}/manifest.json", include_in_schema=False)
    def role_manifest(role: str):
        if role not in ROLES:
            raise HTTPException(404)
        path = f"/app/{role}/"
        return JSONResponse(
            {
                "id": path, "name": ROLES[role], "short_name": ROLES[role],
                "start_url": path, "scope": path, "display": "standalone",
                "background_color": "#fffefc", "theme_color": "#ff6900",
                "icons": [
                    {
                        "src": f"/app/icons/ruvo-{role}-{size}.png",
                        "sizes": f"{size}x{size}",
                        "type": "image/png",
                    }
                    for size in (192, 512)
                ],
            },
            media_type="application/manifest+json",
            headers={"Cache-Control": "no-cache"},
        )

    @app.get("/app/version.json", include_in_schema=False)
    def web_version():
        return JSONResponse({"version": build_ver}, headers=NO_STORE_HEADERS)

    @app.get("/app/push-key.json", include_in_schema=False)
    def web_push_key():
        return JSONResponse({"publicKey": public_key()}, headers={"Cache-Control": "no-store"})

    app.mount("/app", RuvoWebFiles(directory=WEB_ROOT), name="ruvo-web")
