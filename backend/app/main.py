from contextlib import asynccontextmanager
import logging
from pathlib import Path

from fastapi import FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.middleware.gzip import GZipMiddleware
from fastapi.responses import HTMLResponse, JSONResponse
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError
from starlette.staticfiles import StaticFiles

from app.config import settings
from app.database import Base, SessionLocal, engine

from app.models import User, OTPVerification
from app.api.admin_dashboard import router as admin_router
from app.api.analytics import router as analytics_router
from app.api.auth import router as auth_router
from app.api.availability import router as availability_router
from app.api.core_status import router as core_status_router
from app.api.delivery import router as delivery_router
from app.api.devices import router as devices_router
from app.api.food import router as food_router
from app.api.menu_scan import router as menu_scan_router
from app.api.ruvo_web import mount_ruvo_web, render_landing_html
from app.services.fcm_push import firebase_push_ready
from app.services.usage_limits import UsageLimitError

logger = logging.getLogger("ruvo")


def _feature_readiness() -> dict[str, bool]:
    gemini_ready = bool(settings.gemini_api_key.get_secret_value().strip())
    openai_ready = bool(
        settings.openai_api_key.get_secret_value().strip()
        and settings.openai_menu_scan_model.strip()
    )
    email_ready = bool(
        settings.brevo_api_key.get_secret_value().strip()
        or (settings.smtp_host.strip() and settings.smtp_user.strip())
    )
    return {
        "photo_scan": gemini_ready or openai_ready,
        "pixabay_photos": bool(settings.pixabay_api_key.get_secret_value().strip()),
        "email_otp": email_ready,
        "fcm_push": firebase_push_ready(),
    }


@asynccontextmanager
async def lifespan(app: FastAPI):

    Base.metadata.create_all(bind=engine)
    # Safe idempotent migration for offer columns on existing databases
    try:
        with engine.begin() as conn:
            dialect = engine.dialect.name
            if dialect == "postgresql":
                existing = {
                    (row[0], row[1])
                    for row in conn.execute(
                        text(
                            "SELECT table_name, column_name FROM information_schema.columns "
                            "WHERE table_name IN ('food_items', 'driver_availability')"
                        )
                    ).all()
                }
                pg_migrations = [
                    ("food_items", "original_price", "INTEGER"),
                    ("food_items", "offer_label", "VARCHAR(40)"),
                    ("food_items", "offer_starts_at", "TIMESTAMPTZ"),
                    ("food_items", "offer_expires_at", "TIMESTAMPTZ"),
                    ("driver_availability", "order_cutoff_label", "VARCHAR(40)"),
                    ("driver_availability", "order_cutoff_at", "TIMESTAMPTZ"),
                    ("driver_availability", "daily_cutoffs", "JSON"),
                ]
                for tbl, col, col_type in pg_migrations:
                    if (tbl, col) not in existing:
                        conn.execute(text(f"ALTER TABLE {tbl} ADD COLUMN IF NOT EXISTS {col} {col_type}"))
            else:
                cols = {row[1] for row in conn.execute(text("PRAGMA table_info(food_items)")).all()}
                if "original_price" not in cols:
                    conn.execute(text("ALTER TABLE food_items ADD COLUMN original_price INTEGER"))
                if "offer_label" not in cols:
                    conn.execute(text("ALTER TABLE food_items ADD COLUMN offer_label VARCHAR(40)"))
                if "offer_starts_at" not in cols:
                    conn.execute(text("ALTER TABLE food_items ADD COLUMN offer_starts_at DATETIME"))
                if "offer_expires_at" not in cols:
                    conn.execute(text("ALTER TABLE food_items ADD COLUMN offer_expires_at DATETIME"))
                dcols = {row[1] for row in conn.execute(text("PRAGMA table_info(driver_availability)")).all()}
                if "order_cutoff_label" not in dcols:
                    conn.execute(text("ALTER TABLE driver_availability ADD COLUMN order_cutoff_label VARCHAR(40)"))
                if "order_cutoff_at" not in dcols:
                    conn.execute(text("ALTER TABLE driver_availability ADD COLUMN order_cutoff_at DATETIME"))
                if "daily_cutoffs" not in dcols:
                    conn.execute(text("ALTER TABLE driver_availability ADD COLUMN daily_cutoffs JSON"))
    except Exception as exc:
        logger.warning("Offer column migration check skipped: %s", type(exc).__name__)
    features = _feature_readiness()
    missing = [name for name, ready in features.items() if not ready]
    if missing:
        logger.warning("RUVO optional features not configured at startup: %s", ", ".join(missing))

    yield

    engine.dispose()


app = FastAPI(
    title=settings.app_name,
    description="RUVO Delivery Platform API",
    version="1.0.0",
    lifespan=lifespan,
)

app.add_middleware(GZipMiddleware, minimum_size=500)


local_web_origin = (
    r"http://(?:localhost|127\.0\.0\.1)(?::[0-9]+)?"
    if settings.app_env == "development"
    else None
)
if settings.web_app_origin or local_web_origin:
    app.add_middleware(
        CORSMiddleware,
        allow_origins=[settings.web_app_origin] if settings.web_app_origin else [],
        allow_origin_regex=local_web_origin,
        allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE"],
        allow_headers=["Authorization", "Content-Type"],
        expose_headers=["Retry-After"],
    )


@app.exception_handler(UsageLimitError)
def handle_usage_limit_error(_request: Request, exc: UsageLimitError):
    return JSONResponse(
        status_code=429,
        content={
            "success": False,
            "detail": exc.detail,
            "retry_after_seconds": exc.retry_after_seconds,
        },
        headers={"Retry-After": str(exc.retry_after_seconds)},
    )


@app.exception_handler(SQLAlchemyError)
def handle_sqlalchemy_error(_request: Request, exc: SQLAlchemyError):
    logger.warning("Database error: %s", type(exc).__name__)
    return JSONResponse(
        status_code=503,
        content={"success": False, "detail": "Database temporarily unavailable. Please try again."},
    )


@app.exception_handler(Exception)
def handle_unexpected_error(request: Request, exc: Exception):
    logger.exception("Unhandled error on %s %s: %s", request.method, request.url.path, type(exc).__name__)
    try:
        from app.models.analytics import ServerErrorEvent

        with SessionLocal() as db:
            db.add(
                ServerErrorEvent(
                    method=(request.method or "GET")[:12],
                    path=(request.url.path or "/")[:160],
                    error_type=type(exc).__name__[:80],
                    status_code=500,
                )
            )
            db.commit()
    except Exception:
        pass
    return JSONResponse(
        status_code=500,
        content={"success": False, "detail": "Server error. Please try again shortly."},
    )

app.include_router(admin_router)
app.include_router(analytics_router)
app.include_router(auth_router)
app.include_router(availability_router)
app.include_router(delivery_router)
app.include_router(devices_router)
app.include_router(food_router)
app.include_router(menu_scan_router)

_STATIC_DISHES_DIR = Path(__file__).resolve().parent.parent / "static" / "dishes"
if _STATIC_DISHES_DIR.is_dir():
    class _DishStaticFiles(StaticFiles):
        async def get_response(self, path, scope):
            response = await super().get_response(path, scope)
            response.headers["Cache-Control"] = "public, max-age=86400"
            response.headers["Access-Control-Allow-Origin"] = "*"
            return response

    app.mount("/static/dishes", _DishStaticFiles(directory=_STATIC_DISHES_DIR), name="static-dishes")

mount_ruvo_web(app)
if settings.whatsapp_pilot_driver_id:
    from app.api.whatsapp_pilot import router as whatsapp_pilot_router

    app.include_router(whatsapp_pilot_router)
if settings.app_env == "development":
    app.include_router(core_status_router)


@app.get("/")
def root(request: Request):
    accept = (request.headers.get("accept") or "").lower()
    if "application/json" in accept and "text/html" not in accept:
        return {
            "success": True,
            "application": "RUVO",
            "message": "RUVO backend is running.",
        }
    return HTMLResponse(
        render_landing_html(),
        headers={"Cache-Control": "public, max-age=300"},
    )


@app.get("/health")
def health():

    return {
        "success": True,
        "status": "ok",
        "service": "RUVO API",
        "features": _feature_readiness(),
    }


@app.get("/health/db")
def database_health():

    try:

        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))

        payload = {
            "success": True,
            "database": "connected",
            "database_engine": "PostgreSQL",
        }
        if settings.app_env == "development":
            payload["database_name"] = settings.db_name
        return payload

    except SQLAlchemyError:

        raise HTTPException(
            status_code=503,
            detail="Database connection unavailable.",
        )
