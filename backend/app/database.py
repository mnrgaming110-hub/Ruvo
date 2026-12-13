from sqlalchemy import create_engine
from sqlalchemy.engine import URL, make_url
from sqlalchemy.orm import DeclarativeBase, sessionmaker

from app.config import settings

_LOCAL_DB_HOSTS = {"localhost", "127.0.0.1", "::1"}
_PG_DRIVERS = {"postgres", "postgresql", "postgresql+psycopg2", "postgresql+psycopg"}


def build_database_url(
    database_url: str = "",
    *,
    db_host: str = "localhost",
    db_port: int = 5432,
    db_name: str = "black_delivery",
    db_user: str = "postgres",
    db_password: str = "",
    db_sslmode: str = "prefer",
) -> URL:
    raw = database_url.strip()
    if raw:
        url = make_url(raw)
        if url.drivername in _PG_DRIVERS:
            url = url.set(drivername="postgresql+psycopg")
        query = dict(url.query)
        if "sslmode" not in query and url.drivername.startswith("postgresql"):
            host = (url.host or "").lower()
            query["sslmode"] = db_sslmode if host in _LOCAL_DB_HOSTS else "require"
            url = url.set(query=query)
        return url

    return URL.create(
        drivername="postgresql+psycopg",
        username=db_user,
        password=db_password,
        host=db_host,
        port=db_port,
        database=db_name,
        query={"sslmode": db_sslmode},
    )


DATABASE_URL = build_database_url(
    settings.database_url,
    db_host=settings.db_host,
    db_port=settings.db_port,
    db_name=settings.db_name,
    db_user=settings.db_user,
    db_password=settings.db_password,
    db_sslmode=settings.db_sslmode,
)

engine = create_engine(
    DATABASE_URL,
    pool_pre_ping=True,
    pool_size=3,
    max_overflow=4,
    pool_recycle=180,
    pool_timeout=15,
    connect_args={
        "connect_timeout": 10,
        "keepalives": 1,
        "keepalives_idle": 30,
        "keepalives_interval": 10,
        "keepalives_count": 3,
    },
)

SessionLocal = sessionmaker(
    bind=engine,
    autoflush=False,
    expire_on_commit=False,
)


class Base(DeclarativeBase):
    pass
