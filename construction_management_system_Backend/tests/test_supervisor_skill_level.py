"""PATCH /api/supervisor/workers/{worker_id}/skill-level contract tests.

The Flutter Attendance page (supervisor role) was built against this exact
path, body and response shape, so these tests lock the contract down:

* 200 -> {"worker_id", "name", "trade", "previous_trade"} and the stored
  ``workers.trade`` really moved exactly one of the four levels;
* 422 -> illegal ``direction`` and both ladder ends (foreman / general worker);
* 403 -> worker of another supervisor's project, or a non-supervisor caller;
* 404 -> unknown worker id.
"""

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import Project, Supervisor, Worker
from app.routers.auth import mk_tok
from app.routers.workers import router as workers_router
from app.trade_levels import TRADE_LEVELS


@pytest.fixture()
def api(session_factory):
    app = FastAPI(title="supervisor skill level test")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    app.include_router(workers_router, prefix="/api")
    return TestClient(app)


@pytest.fixture()
def scoped(db):
    alpha = Supervisor(
        full_name="Alpha", email="alpha@example.com", password_hash="x",
        role="site_supervisor",
    )
    beta = Supervisor(
        full_name="Beta", email="beta@example.com", password_hash="x",
        role="site_supervisor",
    )
    db.add_all([alpha, beta])
    db.flush()

    project_a = Project(
        project_name="Alpha Site", location_address="A",
        supervisor_id=alpha.supervisor_id,
    )
    project_b = Project(
        project_name="Beta Site", location_address="B",
        supervisor_id=beta.supervisor_id,
    )
    db.add_all([project_a, project_b])
    db.flush()

    # One worker per boundary of the ladder, all inside Alpha's project.
    general = Worker(name="general-guy", email="general-guy@example.com",
                     role="worker", trade="general worker",
                     project_id=project_a.project_id)
    semi = Worker(name="semi-guy", trade="semi skilled worker",
                  project_id=project_a.project_id)
    skilled = Worker(name="skilled-guy", trade="skilled worker",
                     project_id=project_a.project_id)
    foreman = Worker(name="foreman-guy", trade="foreman",
                     project_id=project_a.project_id)
    unassigned = Worker(name="no-site", trade="skilled worker", project_id=None)
    other = Worker(name="beta-guy", trade="semi skilled worker",
                   project_id=project_b.project_id)
    db.add_all([general, semi, skilled, foreman, unassigned, other])
    db.commit()

    return {
        "alpha": {"Authorization": f"Bearer {mk_tok('alpha@example.com', 'supervisor')}"},
        "beta": {"Authorization": f"Bearer {mk_tok('beta@example.com', 'supervisor')}"},
        "worker": {"Authorization": f"Bearer {mk_tok('general-guy@example.com', 'worker')}"},
        "general": general.worker_id,
        "semi": semi.worker_id,
        "skilled": skilled.worker_id,
        "foreman": foreman.worker_id,
        "unassigned": unassigned.worker_id,
        "other": other.worker_id,
    }


def _patch(api, worker_id, direction, headers):
    return api.patch(
        f"/api/supervisor/workers/{worker_id}/skill-level",
        json={"direction": direction},
        headers=headers,
    )


# 1. Happy paths ------------------------------------------------------------

def test_promote_moves_one_level_up(api, scoped, db):
    r = _patch(api, scoped["semi"], "promote", scoped["alpha"])
    assert r.status_code == 200, r.text
    body = r.json()
    assert body == {
        "worker_id": scoped["semi"],
        "name": "semi-guy",
        "trade": "skilled worker",
        "previous_trade": "semi skilled worker",
    }
    db.expire_all()
    assert db.get(Worker, scoped["semi"]).trade == "skilled worker"


def test_demote_moves_one_level_down(api, scoped, db):
    r = _patch(api, scoped["skilled"], "demote", scoped["alpha"])
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["trade"] == "semi skilled worker"
    assert body["previous_trade"] == "skilled worker"
    db.expire_all()
    assert db.get(Worker, scoped["skilled"]).trade == "semi skilled worker"


def test_full_ladder_up_and_down(api, scoped, db):
    """Walking the whole ladder proves the step is exactly one and in order."""
    worker_id = scoped["general"]
    for expected in TRADE_LEVELS[1:]:
        r = _patch(api, worker_id, "promote", scoped["alpha"])
        assert r.status_code == 200, r.text
        assert r.json()["trade"] == expected
    for expected in reversed(TRADE_LEVELS[:-1]):
        r = _patch(api, worker_id, "demote", scoped["alpha"])
        assert r.status_code == 200, r.text
        assert r.json()["trade"] == expected
    db.expire_all()
    assert db.get(Worker, worker_id).trade == "general worker"


# 2. Ladder boundaries ------------------------------------------------------

def test_foreman_cannot_be_promoted(api, scoped, db):
    r = _patch(api, scoped["foreman"], "promote", scoped["alpha"])
    assert r.status_code == 422, r.text
    db.expire_all()
    assert db.get(Worker, scoped["foreman"]).trade == "foreman"


def test_general_worker_cannot_be_demoted(api, scoped, db):
    r = _patch(api, scoped["general"], "demote", scoped["alpha"])
    assert r.status_code == 422, r.text
    db.expire_all()
    assert db.get(Worker, scoped["general"]).trade == "general worker"


# 3. Illegal direction ------------------------------------------------------

@pytest.mark.parametrize("direction", ["upgrade", "PROMOTE", "", None, 1, "promote "])
def test_illegal_direction_is_rejected(api, scoped, direction):
    r = api.patch(
        f"/api/supervisor/workers/{scoped['semi']}/skill-level",
        json={"direction": direction},
        headers=scoped["alpha"],
    )
    assert r.status_code == 422, r.text


def test_missing_direction_is_rejected(api, scoped):
    r = api.patch(
        f"/api/supervisor/workers/{scoped['semi']}/skill-level",
        json={},
        headers=scoped["alpha"],
    )
    assert r.status_code == 422, r.text


# 4. Unknown worker ---------------------------------------------------------

def test_unknown_worker_returns_404(api, scoped):
    r = _patch(api, 999999, "promote", scoped["alpha"])
    assert r.status_code == 404, r.text


# 5. Project scope and role -------------------------------------------------

def test_other_supervisors_worker_returns_403(api, scoped, db):
    r = _patch(api, scoped["other"], "promote", scoped["alpha"])
    assert r.status_code == 403, r.text
    db.expire_all()
    assert db.get(Worker, scoped["other"]).trade == "semi skilled worker"


def test_worker_without_project_returns_403(api, scoped):
    r = _patch(api, scoped["unassigned"], "promote", scoped["alpha"])
    assert r.status_code == 403, r.text


def test_non_supervisor_role_returns_403(api, scoped, db):
    r = _patch(api, scoped["general"], "promote", scoped["worker"])
    assert r.status_code == 403, r.text
    db.expire_all()
    assert db.get(Worker, scoped["general"]).trade == "general worker"


def test_anonymous_request_is_rejected(api, scoped):
    r = _patch(api, scoped["general"], "promote", {})
    assert r.status_code == 401, r.text
