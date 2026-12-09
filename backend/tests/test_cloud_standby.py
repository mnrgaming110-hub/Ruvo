"""No live credentials or external providers needed."""
from fastapi.testclient import TestClient
from app.config import settings
from app.main import app
from app.database import Base


def test_standby_blocks_business_and_skips_schema_creation(monkeypatch):
    monkeypatch.setattr(settings, "cloud_role", "standby")

    def forbidden(*args, **kwargs):
        raise AssertionError("Standby attempted schema creation")

    monkeypatch.setattr(Base.metadata, "create_all", forbidden)
    with TestClient(app) as client:
        health = client.get("/health")
        assert health.status_code == 200
        assert health.json()["cloud_role"] == "standby"
        assert client.get("/health/db").status_code == 200
        for method, path in [("GET", "/api/food/menu"), ("POST", "/api/food/orders"),
                             ("GET", "/"), ("POST", "/health")]:
            response = client.request(method, path)
            assert response.status_code == 503
            assert response.headers["Retry-After"] == "30"
