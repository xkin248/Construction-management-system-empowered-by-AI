"""trade write-path validation: no unusable string may reach workers.trade / tasks.trade.

Two contract layers are covered:

* schema models (``WorkerCreate`` / ``WorkerAuthCreate`` / ``TaskCreate``) - the
  Pydantic entry points used by POST /workers, POST /auth/register/worker and
  anything that builds from a schema;
* the dict-payload task endpoints (``POST /tasks`` and ``PUT /tasks/{id}``) -
  they take ``Dict[str, Any]``, so Pydantic never sees the body and the raw
  string used to be written straight into ``tasks.trade`` (this is how the
  unusable value ``426788`` reached the production database).

Both layers now share ``app.trade_levels.normalise_trade``: legacy fine-grained
trades and their aliases collapse to one of the four levels, empty stays NULL,
anything else is rejected with 422 instead of being stored.

Everything runs on the in-memory SQLite fixture from ``conftest.py``; the
production Supabase database is never touched.
"""
import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient
from pydantic import ValidationError

from app.database import get_db
from app.models import Project, Manager, Task, Worker
from app.routers.auth import mk_tok, router as auth_router
from app.schemas import TaskCreate, TaskOut, WorkerAuthCreate, WorkerAuthOut, WorkerCreate, WorkerOut
from app.trade_levels import TRADE_LEVELS

DIRTY_TRADE = "426788"
DIRTY_REASON = "trade must be one of: " + ", ".join(TRADE_LEVELS)


# ── seed helpers ────────────────────────────────────────────────────────────

def make_project(db, name="Trade Project"):
    manager = db.query(Manager).filter(Manager.email == "trade@example.com").first()
    if manager is None:
        manager = Manager(
            full_name="Trade Manager",
            email="trade@example.com",
            password_hash="x",
            role="site_manager",
        )
        db.add(manager)
        db.flush()
    project = Project(
        project_name=name,
        location_address="1 Jalan Trade",
        status="planning",
        progress=0.0,
        manager_id=manager.manager_id,
    )
    db.add(project)
    db.commit()
    db.refresh(project)
    return project


def manager_headers():
    return {"Authorization": f"Bearer {mk_tok('trade@example.com', 'manager')}"}


# ── 1. schema layer: registration / worker / task writes ─────────────────────

def registration_payload(trade):
    return {
        "name": "Trade Check",
        "email": "trade.check@example.com",
        "password": "secret123",
        "ic_number": "900101010002",
        "trade": trade,
    }


def test_worker_auth_create_rejects_unusable_trade():
    """Registration schema rejects the dirty value instead of storing it."""
    with pytest.raises(ValidationError) as excinfo:
        WorkerAuthCreate(**registration_payload(DIRTY_TRADE))
    assert DIRTY_REASON in str(excinfo.value)


def test_worker_auth_create_accepts_the_four_levels():
    """Every legal level passes, and legacy/alias spellings collapse to a level."""
    cases = {
        "general worker": "general worker",
        "Semi-Skilled Worker": "semi skilled worker",
        "SKILLED WORKER": "skilled worker",
        " Foreman ": "foreman",
        # legacy fine-grained trades stay writable, but as their level
        "electrician": "skilled worker",
        "scaffolder": "semi skilled worker",
    }
    for raw, expected in cases.items():
        assert WorkerAuthCreate(**registration_payload(raw)).trade == expected


def test_worker_create_and_task_create_share_the_same_contract():
    """POST /workers and POST /tasks schemas behave exactly like registration."""
    with pytest.raises(ValidationError):
        WorkerCreate(name="Ali", trade=DIRTY_TRADE)
    with pytest.raises(ValidationError):
        TaskCreate(task_name="Terminate DB cables", project_id=1, trade=DIRTY_TRADE)

    assert WorkerCreate(name="Ali", trade="Foreman").trade == "foreman"
    assert TaskCreate(task_name="Terminate DB cables", project_id=1, trade="Electrical").trade == "skilled worker"
    # trade is optional on both records: empty means NULL, never "".
    assert WorkerCreate(name="Ali", trade="   ").trade is None
    assert TaskCreate(task_name="No trade task", project_id=1).trade is None


# ── 2. registration endpoint: schema rejection happens before any write ─────

@pytest.fixture()
def auth_client(session_factory):
    """TestClient with the auth router mounted on the in-memory database."""
    app = FastAPI(title="auth-test")
    app.include_router(auth_router, prefix="/api")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    return TestClient(app)


def test_registration_endpoint_rejects_unusable_trade(auth_client, db):
    resp = auth_client.post(
        "/api/auth/register/worker", json=registration_payload(DIRTY_TRADE)
    )
    assert resp.status_code == 422, resp.text
    assert DIRTY_REASON in resp.text
    # Nothing was persisted by the rejected request.
    db.expire_all()
    assert db.query(Worker).filter(Worker.email == "trade.check@example.com").count() == 0


# ── 3. dict-payload task endpoints (the actual production write path) ───────

def test_create_task_endpoint_rejects_unusable_trade(client, db):
    project = make_project(db)
    resp = client.post(
        "/api/tasks",
        json={"task_name": "Dirty task", "project_id": project.project_id, "trade": DIRTY_TRADE},
        headers=manager_headers(),
    )
    assert resp.status_code == 422, resp.text
    assert DIRTY_REASON in resp.text
    db.expire_all()
    assert db.query(Task).filter(Task.task_name == "Dirty task").count() == 0


def test_create_task_endpoint_normalises_legal_and_legacy_trade(client, db):
    project = make_project(db)
    resp = client.post(
        "/api/tasks",
        json={"task_name": "Clean task", "project_id": project.project_id, "trade": "Electrician",
              "required_specialty": "electrical"},
        headers=manager_headers(),
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["trade"] == "skilled worker"
    db.expire_all()
    stored = db.query(Task).filter(Task.task_name == "Clean task").one()
    assert stored.trade == "skilled worker"


def test_update_task_endpoint_rejects_unusable_trade(client, db):
    project = make_project(db)
    task = Task(
        task_name="Existing task",
        project_id=project.project_id,
        status="pending",
        priority="medium",
        trade="foreman",
    )
    db.add(task)
    db.commit()
    db.refresh(task)

    resp = client.put(
        f"/api/tasks/{task.task_id}",
        json={"trade": DIRTY_TRADE},
        headers=manager_headers(),
    )
    assert resp.status_code == 422, resp.text
    assert DIRTY_REASON in resp.text
    # The stored value is untouched by the rejected update.
    db.expire_all()
    assert db.get(Task, task.task_id).trade == "foreman"


def test_update_task_endpoint_normalises_legacy_trade(client, db):
    project = make_project(db)
    task = Task(
        task_name="Legacy task",
        project_id=project.project_id,
        status="pending",
        priority="medium",
        trade=None,
    )
    db.add(task)
    db.commit()
    db.refresh(task)

    resp = client.put(
        f"/api/tasks/{task.task_id}",
        json={"trade": "Scaffolder"},
        headers=manager_headers(),
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["trade"] == "semi skilled worker"
    db.expire_all()
    assert db.get(Task, task.task_id).trade == "semi skilled worker"


# ── 4. read models must keep surviving rows written before the fix ──────────

def test_read_models_still_accept_historical_dirty_rows(db):
    """Old rows (e.g. ``426788``) must serialise instead of raising 500."""
    project = make_project(db)
    worker = Worker(
        name="Legacy Worker",
        email="legacy.trade@example.com",
        password_hash="x",
        trade=DIRTY_TRADE,
    )
    task = Task(
        task_name="Legacy dirty task",
        project_id=project.project_id,
        status="pending",
        priority="medium",
        trade=DIRTY_TRADE,
    )
    db.add_all([worker, task])
    db.commit()
    db.refresh(worker)
    db.refresh(task)

    assert WorkerOut.model_validate(worker).trade == DIRTY_TRADE
    assert WorkerAuthOut.model_validate(worker).trade == DIRTY_TRADE
    assert TaskOut.model_validate(task).trade == DIRTY_TRADE
