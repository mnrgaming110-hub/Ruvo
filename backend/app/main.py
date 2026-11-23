from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import text
from sqlalchemy.exc import SQLAlchemyError

from app.config import settings
from app.database import engine, Base

from app.models import User, OTPVerification
from app.api.auth import router as auth_router
from app.api.availability import router as availability_router
from app.api.core_status import router as core_status_router
from app.api.delivery import router as delivery_router
from app.api.food import router as food_router
from app.api.menu_scan import router as menu_scan_router


@asynccontextmanager
async def lifespan(app: FastAPI):

    Base.metadata.create_all(bind=engine)

    yield

    engine.dispose()


app = FastAPI(
    title=settings.app_name,
    description="RUVO Delivery Platform API",
    version="1.0.0",
    lifespan=lifespan,
)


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
        allow_methods=["GET", "POST"],
        allow_headers=["Authorization", "Content-Type"],
    )

app.include_router(auth_router)
app.include_router(availability_router)
app.include_router(delivery_router)
app.include_router(food_router)
app.include_router(menu_scan_router)
if settings.app_env == "development":
    app.include_router(core_status_router)


@app.get("/")
def root():

    return {
        "success": True,
        "application": "RUVO",
        "message": "RUVO backend is running.",
    }


@app.get("/health")
def health():

    return {
        "success": True,
        "status": "healthy",
        "service": "RUVO API",
    }


@app.get("/health/db")
def database_health():

    try:

        with engine.connect() as connection:
            connection.execute(text("SELECT 1"))

        return {
            "success": True,
            "database": "connected",
            "database_name": settings.db_name,
            "database_engine": "PostgreSQL",
        }

    except SQLAlchemyError:

        raise HTTPException(
            status_code=503,
            detail="Database connection unavailable.",
        )
