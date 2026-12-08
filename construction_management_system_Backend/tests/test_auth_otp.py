"""OTP requirements for public registration and password reset."""

import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import Project, Supervisor, Worker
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
        "role": "worker",
        **extra,
    }


def invite_project(db, code="A1B2C3D4E5F6G7H8"):
    supervisor = Supervisor(
        full_name="Invite Owner",
        email=f"{code.lower()}@example.com",
        password_hash=auth.hpw("password"),
        role="site_supervisor",
    )
    db.add(supervisor)
    db.commit()
    project = Project(
        project_name="Invite Project",
        location_address="Site A",
        supervisor_id=supervisor.supervisor_id,
        worker_invite_code=code,
    )
    db.add(project)
    db.commit()
    return project


def test_public_worker_registration_requires_and_consumes_otp(otp_api, supabase_otp, db):
    project = invite_project(db)
    payload = registration_payload(invite_code=project.worker_invite_code)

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
    assert worker.project_id == project.project_id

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


def test_only_site_supervisor_can_bypass_public_registration_otp(otp_api, db):
    supervisor = Supervisor(
        full_name="Owner",
        email="owner@example.com",
        password_hash=auth.hpw("password"),
        role="site_supervisor",
    )
    outsider = Supervisor(
        full_name="Other",
        email="other@example.com",
        password_hash=auth.hpw("password"),
        role="site_supervisor",
    )
    db.add_all([supervisor, outsider])
    db.commit()
    own_project = Project(project_name="Owned", location_address="A", supervisor_id=supervisor.supervisor_id)
    other_project = Project(project_name="Other", location_address="B", supervisor_id=outsider.supervisor_id)
    db.add_all([own_project, other_project])
    db.commit()

    headers = {"Authorization": f"Bearer {auth.mk_tok(supervisor.email, 'supervisor')}"}
    allowed = otp_api.post(
        "/api/auth/register/worker",
        json=registration_payload("supervisor.created@example.com", project_id=own_project.project_id),
        headers=headers,
    )
    assert allowed.status_code == 200, allowed.text

    forbidden = otp_api.post(
        "/api/auth/register/worker",
        json=registration_payload("cross-project@example.com", project_id=other_project.project_id),
        headers=headers,
    )
    assert forbidden.status_code == 403


def test_public_registration_rejects_missing_or_invalid_invite_code(otp_api, supabase_otp, db):
    project = invite_project(db, code="P1R0J3CT1NV1T3D1")
    payload = registration_payload("invite.worker@example.com")
    requested = otp_api.post(
        "/api/auth/otp/registration/request", json={"email": payload["email"]}
    )
    assert requested.status_code == 202

    missing = otp_api.post(
        "/api/auth/register/worker", json={**payload, "otp_code": "123456"}
    )
    assert missing.status_code == 400

    invalid = otp_api.post(
        "/api/auth/register/worker",
        json={**payload, "invite_code": "NOTAREALCODE1234", "otp_code": "123456"},
    )
    assert invalid.status_code == 400

    valid = otp_api.post(
        "/api/auth/register/worker",
        json={
            **payload,
            "invite_code": "p1r0-j3ct 1nv1t3d1",
            "otp_code": "123456",
        },
    )
    assert valid.status_code == 200, valid.text
    worker = db.query(Worker).filter(Worker.email == payload["email"]).one()
    assert worker.project_id == project.project_id
