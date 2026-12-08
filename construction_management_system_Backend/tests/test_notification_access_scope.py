"""Authorization regression tests for FCM registration and worker feeds."""

import os
import sys

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from sqlalchemy import create_engine
from sqlalchemy.orm import sessionmaker
from sqlalchemy.pool import StaticPool

BACKEND_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if BACKEND_ROOT not in sys.path:
    sys.path.insert(0, BACKEND_ROOT)

from app import models  # noqa: E402,F401
from app.database import Base, get_db  # noqa: E402
from app.routers.auth import cu  # noqa: E402
from app.routers.notifications import router as notifications_router  # noqa: E402
from app.schemas import CurrentUser  # noqa: E402


@pytest.fixture()
def session_factory():
    engine = create_engine(
        "sqlite://",
        connect_args={"check_same_thread": False},
        poolclass=StaticPool,
    )
    Base.metadata.create_all(engine)
    yield sessionmaker(autocommit=False, autoflush=False, bind=engine)
    Base.metadata.drop_all(engine)
    engine.dispose()


@pytest.fixture()
def seeded(session_factory):
    session = session_factory()
    try:
        sup_a = models.Supervisor(full_name="A", email="a@example.com", password_hash="x")
        sup_b = models.Supervisor(full_name="B", email="b@example.com", password_hash="x")
        session.add_all([sup_a, sup_b])
        session.flush()
        project_a = models.Project(
            project_name="A", location_address="A", supervisor_id=sup_a.supervisor_id
        )
        project_b = models.Project(
            project_name="B", location_address="B", supervisor_id=sup_b.supervisor_id
        )
        session.add_all([project_a, project_b])
        session.flush()
        worker_a = models.Worker(
            name="Worker A", email="worker-a@example.com", role="worker",
            project_id=project_a.project_id,
        )
        worker_b = models.Worker(
            name="Worker B", email="worker-b@example.com", role="worker",
            project_id=project_b.project_id,
        )
        session.add_all([worker_a, worker_b])
        session.commit()
        return {
            "sup_a": sup_a.supervisor_id,
            "sup_b": sup_b.supervisor_id,
            "worker_a": worker_a.worker_id,
            "worker_b": worker_b.worker_id,
        }
    finally:
        session.close()


def _client(session_factory, user):
    app = FastAPI(title="test")
    app.include_router(notifications_router, prefix="/api")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    app.dependency_overrides[cu] = lambda: user
    return TestClient(app)


def _worker_user(worker_id):
    return CurrentUser(
        user_type="worker", id=worker_id, worker_id=worker_id,
        email="worker@example.com", name="Worker", role="worker",
    )


def _supervisor_user(supervisor_id):
    return CurrentUser(
        user_type="supervisor", id=supervisor_id, supervisor_id=supervisor_id,
        email="supervisor@example.com", name="Supervisor", role="site_supervisor",
    )


def test_fcm_registration_uses_authenticated_user_not_payload(session_factory, seeded):
    client = _client(session_factory, _worker_user(seeded["worker_a"]))
    response = client.post(
        "/api/notifications/register-token",
        json={
            "token": "worker-a-device-token",
            "user_id": seeded["worker_b"],
            "user_type": "supervisor",
        },
    )

    assert response.status_code == 200, response.text
    assert response.json() == {
        "ok": True,
        "user_type": "worker",
        "user_id": seeded["worker_a"],
    }
    session = session_factory()
    try:
        assert session.get(models.Worker, seeded["worker_a"]).fcm_token == "worker-a-device-token"
        assert session.get(models.Worker, seeded["worker_b"]).fcm_token is None
    finally:
        session.close()


def test_worker_cannot_read_another_workers_notifications(session_factory, seeded):
    client = _client(session_factory, _worker_user(seeded["worker_a"]))
    response = client.get(f"/api/notifications/worker/{seeded['worker_b']}")
    assert response.status_code == 403, response.text


def test_supervisor_only_reads_workers_in_own_project(session_factory, seeded):
    client = _client(session_factory, _supervisor_user(seeded["sup_a"]))
    own_response = client.get(f"/api/notifications/worker/{seeded['worker_a']}")
    other_response = client.get(f"/api/notifications/worker/{seeded['worker_b']}")

    assert own_response.status_code == 200, own_response.text
    assert other_response.status_code == 403, other_response.text
