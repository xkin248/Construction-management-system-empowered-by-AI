"""OTP requirements for public registration and password reset."""

import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import Project, Manager, Worker
from app.routers import auth


@pytest.fixture()
def otp_api(session_factory):
    app = FastAPI(title="otp-test")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    app.include_router(auth.router, prefix="/api")
    return TestClient(app)


@pytest.fixture()
def supabase_otp(monkeypatch):
    delivered = []
    issued = {}

    def send(*, email, create_user):
        if email in issued:
            raise HTTPException(429, "Please wait before requesting another verification code.")
        issued[email] = "123456"
        delivered.append({"email": email, "create_user": create_user})

    def verify(*, email, code):
        if issued.pop(email, None) != code:
            raise HTTPException(400, "Invalid verification code")

    monkeypatch.setattr(auth, "send_supabase_email_otp", send)
    monkeypatch.setattr(auth, "verify_supabase_email_otp", verify)
    return delivered


def registration_payload(email="new.worker@example.com", **extra):
    return {
        "name": "New Worker",
        "email": email,
        "password": "secure-pass",
        "phone": "+60123456789",
        "ic_number": "900101010001",
        "role": "worker",
        **extra,
    }


def sample_project(db, code="A1B2C3D4E5F6G7H8"):
    manager = Manager(
        full_name="Invite Owner",
        email=f"{code.lower()}@example.com",
        password_hash=auth.hpw("password"),
        role="site_manager",
    )
    db.add(manager)
    db.commit()
    project = Project(
        project_name="Invite Project",
        location_address="Site A",
        manager_id=manager.manager_id,
    )
    db.add(project)
    db.commit()
    return project


@pytest.mark.parametrize("ic_value", [None, "", "   "])
def test_registration_rejects_missing_ic_before_otp_verification(otp_api, supabase_otp, db, ic_value):
    payload = registration_payload("ic-check@example.com", ic_number=ic_value, otp_code="123456")
    assert otp_api.post("/api/auth/otp/registration/request", json={"email": payload["email"]}).status_code == 202
    rejected = otp_api.post("/api/auth/register/worker", json=payload)
    assert rejected.status_code == 422
    assert db.query(Worker).filter(Worker.email == payload["email"]).count() == 0
    # Schema rejection must not consume the already-issued verification code.
    accepted = otp_api.post("/api/auth/register/worker", json={**payload, "ic_number": "  900101010001  "})
    assert accepted.status_code == 200, accepted.text
    assert db.query(Worker).filter(Worker.email == payload["email"]).one().ic_number == "900101010001"


def test_registration_rejects_omitted_ic(otp_api, db):
    payload = registration_payload("missing-ic@example.com", otp_code="123456")
    del payload["ic_number"]
    assert otp_api.post("/api/auth/register/worker", json=payload).status_code == 422
    assert db.query(Worker).filter(Worker.email == payload["email"]).count() == 0


def test_public_worker_registration_requires_and_consumes_otp(otp_api, supabase_otp, db):
    payload = registration_payload()

    assert otp_api.post("/api/auth/register/worker", json=payload).status_code == 400

    requested = otp_api.post(
        "/api/auth/otp/registration/request", json={"email": payload["email"]}
    )
    assert requested.status_code == 202, requested.text
    assert supabase_otp == [{"email": payload["email"], "create_user": True}]

    created = otp_api.post(
        "/api/auth/register/worker",
        json={**payload, "otp_code": "123456"},
    )
    assert created.status_code == 200, created.text
    worker = db.query(Worker).filter(Worker.email == payload["email"]).one()
    # Self-registered workers start unassigned; a manager assigns them.
    assert worker.project_id is None

    # The same code cannot create another account.
    replay = otp_api.post(
        "/api/auth/register/worker",
        json={
            **registration_payload("replay.worker@example.com"),
            "otp_code": "123456",
        },
    )
    assert replay.status_code == 400


def test_registration_otp_is_rate_limited_and_not_sent_to_existing_account(otp_api, supabase_otp, db):
    email = "slow.worker@example.com"
    first = otp_api.post("/api/auth/otp/registration/request", json={"email": email})
    assert first.status_code == 202
    assert otp_api.post("/api/auth/otp/registration/request", json={"email": email}).status_code == 429

    db.add(Worker(name="Existing", email="existing@example.com", password_hash=auth.hpw("password")))
    db.commit()
    existing = otp_api.post(
        "/api/auth/otp/registration/request", json={"email": "existing@example.com"}
    )
    assert existing.status_code == 400
    assert supabase_otp == [{"email": email, "create_user": True}]


def test_password_reset_requires_single_use_otp_without_email_enumeration(otp_api, supabase_otp, db):
    worker = Worker(
        name="Ali",
        email="ali@example.com",
        password_hash=auth.hpw("old-password"),
        role="worker",
    )
    db.add(worker)
    db.commit()

    unknown = otp_api.post(
        "/api/auth/otp/password-reset/request", json={"email": "unknown@example.com"}
    )
    assert unknown.status_code == 202
    assert supabase_otp == []

    requested = otp_api.post(
        "/api/auth/otp/password-reset/request", json={"email": worker.email}
    )
    assert requested.status_code == 202
    assert supabase_otp == [{"email": worker.email, "create_user": True}]

    reset = otp_api.post(
        "/api/auth/password/reset",
        json={"email": worker.email, "otp_code": "123456", "password": "new-password"},
    )
    assert reset.status_code == 200, reset.text
    db.refresh(worker)
    assert auth.vpw("new-password", worker.password_hash)

    replay = otp_api.post(
        "/api/auth/password/reset",
        json={"email": worker.email, "otp_code": "123456", "password": "another-password"},
    )
    assert replay.status_code == 400


def test_wrong_password_reset_code_does_not_change_password(otp_api, supabase_otp, db):
    worker = Worker(
        name="Reset Worker",
        email="reset-worker@example.com",
        password_hash=auth.hpw("old-password"),
        role="worker",
    )
    db.add(worker)
    db.commit()
    assert otp_api.post(
        "/api/auth/otp/password-reset/request", json={"email": worker.email}
    ).status_code == 202

    response = otp_api.post(
        "/api/auth/password/reset",
        json={"email": worker.email, "otp_code": "999999", "password": "new-password"},
    )
    assert response.status_code == 400
    db.refresh(worker)
    assert auth.vpw("old-password", worker.password_hash)
    assert not auth.vpw("new-password", worker.password_hash)


def test_only_site_manager_can_bypass_public_registration_otp(otp_api, db):
    manager = Manager(
        full_name="Owner",
        email="owner@example.com",
        password_hash=auth.hpw("password"),
        role="site_manager",
    )
    outsider = Manager(
        full_name="Other",
        email="other@example.com",
        password_hash=auth.hpw("password"),
        role="site_manager",
    )
    db.add_all([manager, outsider])
    db.commit()
    own_project = Project(project_name="Owned", location_address="A", manager_id=manager.manager_id)
    other_project = Project(project_name="Other", location_address="B", manager_id=outsider.manager_id)
    db.add_all([own_project, other_project])
    db.commit()

    headers = {"Authorization": f"Bearer {auth.mk_tok(manager.email, 'manager')}"}
    allowed = otp_api.post(
        "/api/auth/register/worker",
        json=registration_payload("manager.created@example.com", project_id=own_project.project_id),
        headers=headers,
    )
    assert allowed.status_code == 200, allowed.text

    shared = otp_api.post(
        "/api/auth/register/worker",
        json={**registration_payload("cross-project@example.com", project_id=other_project.project_id),
              "ic_number": "900101010002"},
        headers=headers,
    )
    assert shared.status_code == 200, shared.text
    assert shared.json()['project_id'] == other_project.project_id


def test_public_registration_cannot_choose_a_project(otp_api, supabase_otp, db):
    project = sample_project(db, code="P1R0J3CT1NV1T3D1")
    payload = registration_payload("no.project@example.com")
    requested = otp_api.post(
        "/api/auth/otp/registration/request", json={"email": payload["email"]}
    )
    assert requested.status_code == 202

    chosen = otp_api.post(
        "/api/auth/register/worker",
        json={**payload, "project_id": project.project_id, "otp_code": "123456"},
    )
    assert chosen.status_code == 400

    # A missing invite_code field is accepted: public self-registration no
    # longer needs one, and stray legacy values are simply ignored.
    unassigned = otp_api.post(
        "/api/auth/register/worker",
        json={**payload, "invite_code": "LEGACYTENANT01", "otp_code": "123456"},
    )
    assert unassigned.status_code == 200, unassigned.text
    worker = db.query(Worker).filter(Worker.email == payload["email"]).one()
    assert worker.project_id is None
