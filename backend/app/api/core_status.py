from datetime import datetime, timezone
from ipaddress import ip_address

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from sqlalchemy.exc import SQLAlchemyError
from sqlalchemy.orm import Session

from app.api.delivery import get_db
from app.api.food import menu_items
from app.config import settings


router = APIRouter(prefix="/api/dev/core", tags=["RUVO CORE preview"])


def check_result(name: str, status: str, detail: str) -> dict:
    return {"name": name, "status": status, "detail": detail}


def catalog_checks(db: Session) -> list[dict]:
    dinner = [item for item in menu_items(db) if item.get("preview_dinner")]
    dishes = {(item["category"], item["dish"]) for item in dinner}
    with_photo = {
        (item["category"], item["dish"]) for item in dinner if item.get("photo")
    }
    missing = sorted(name for _, name in dishes - with_photo)
    photo_detail = f"{len(with_photo)} of {len(dishes)} dinner dishes have a photo reference."
    if missing:
        photo_detail += f" Missing: {', '.join(missing)}."
    return [
        check_result(
            "Catalog check",
            "Passed" if len(dinner) == 58 and len(dishes) == 38 else "Needs review",
            f"{len(dishes)} dinner dishes and {len(dinner)} priced choices returned from the database.",
        ),
        check_result(
            "Photo coverage check",
            "Needs review" if missing or not dishes else "Passed",
            photo_detail,
        ),
    ]


@router.get("/status")
def run_core_checks(
    request: Request, response: Response, db: Session = Depends(get_db)
) -> dict:
    if (
        settings.app_env != "development"
        or request.client is None
        or request.headers.get("x-forwarded-for")
        or request.headers.get("cf-connecting-ip")
    ):
        raise HTTPException(404, "Not found.")
    try:
        local = ip_address(request.client.host).is_loopback
    except ValueError:
        local = False
    if not local:
        raise HTTPException(404, "Not found.")

    response.headers["Cache-Control"] = "no-store"
    try:
        checks = catalog_checks(db)
    except SQLAlchemyError:
        checks = [
            check_result("Catalog check", "Unavailable", "The preview database could not be read."),
            check_result("Photo coverage check", "Unavailable", "The catalog check could not run."),
        ]
    paths = request.app.openapi()["paths"]
    driver_paths = {
        "/api/food/driver/menu",
        "/api/food/driver/orders/{order_id}/location",
        "/api/food/orders/{order_id}/location",
    }
    mounted = len(driver_paths.intersection(paths))
    checks.append(check_result(
        "Driver integration check",
        "Passed" if mounted == len(driver_paths) else "Needs review",
        f"{mounted}/{len(driver_paths)} menu and location routes are registered.",
    ))

    has_key = bool(settings.openai_api_key.get_secret_value().strip())
    integrations = []
    for name, model in (
        ("Price-list reader", settings.openai_menu_scan_model),
        ("Delivery-note translator", settings.openai_translation_model),
    ):
        missing_settings = []
        if not has_key:
            missing_settings.append("API key")
        if not model.strip():
            missing_settings.append("model")
        integrations.append(check_result(
            name,
            "Needs configuration" if missing_settings else "Configured",
            f"Missing: {' and '.join(missing_settings)}."
            if missing_settings else "Configured. This check does not call OpenAI.",
        ))

    return {
        "success": True,
        "checked_at": datetime.now(timezone.utc).isoformat(),
        "checks": checks,
        "openai": integrations,
    }
