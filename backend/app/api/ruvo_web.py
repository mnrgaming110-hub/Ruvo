from hashlib import sha256
import html as html_escape
import os
from pathlib import Path

from fastapi import FastAPI, HTTPException, Query
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse, Response
from sqlalchemy import func, select
from starlette.staticfiles import StaticFiles

from app.config import settings
from app.database import SessionLocal
from app.models.food import DriverCatalogGrant, FoodItem
from app.models.food_deleted import DeletedFoodItem
from app.models.user import User
from app.services.web_push import public_key

WEB_ROOT = Path(__file__).resolve().parent.parent / "ruvo_web"
ROLES = {"order": "RUVO Order", "rider": "RUVO Rider"}
NO_STORE_HEADERS = {
    "Cache-Control": "no-store, no-cache, must-revalidate, max-age=0",
    "Pragma": "no-cache",
}


def _public_origin() -> str:
    return (settings.web_app_origin or "https://ruvo-staging.de.deplexo.com").rstrip("/")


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
            dish_count = int(
                db.scalar(
                    select(func.count(FoodItem.id)).where(
                        FoodItem.seller_id.in_(seller_ids),
                        FoodItem.available.is_(True),
                        FoodItem.id.notin_(deleted_ids),
                    )
                )
                or 0
            )
            return driver.full_name.strip() or "RUVO Rider", dish_count
    except Exception:
        return None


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
        f'<meta property="og:url" content="{og_url}">'
        f'<meta property="og:title" content="{og_title}">'
        f'<meta property="og:description" content="{desc}">'
        f'<meta property="og:image" content="{og_image}">'
        f'<meta property="og:image:width" content="512">'
        f'<meta property="og:image:height" content="512">'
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
        html = html.replace("</body>", f"{build_auto_update_script(build_ver)}</body>", 1)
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
