"""Project-scoped worker invitation codes are supervisor-only."""

from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import Project, Supervisor
from app.routers.auth import mk_tok
from app.routers.projects import router as projects_router


def _client(session_factory):
    app = FastAPI(title="invite-test")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    app.include_router(projects_router, prefix="/api")
    return TestClient(app)


def test_supervisor_can_create_only_own_project_invite(session_factory):
    session = session_factory()
    try:
        owner = Supervisor(full_name="Owner", email="owner@example.com", password_hash="x")
        outsider = Supervisor(full_name="Other", email="other@example.com", password_hash="x")
        session.add_all([owner, outsider])
        session.flush()
        project = Project(
            project_name="Owned", location_address="Site", supervisor_id=owner.supervisor_id
        )
        session.add(project)
        session.commit()
        owner_token = mk_tok(owner.email, "supervisor")
        outsider_token = mk_tok(outsider.email, "supervisor")
        project_id = project.project_id
    finally:
        session.close()

    client = _client(session_factory)
    first = client.post(
        f"/api/projects/{project_id}/worker-invite",
        headers={"Authorization": f"Bearer {owner_token}"},
    )
    assert first.status_code == 200, first.text
    code = first.json()["invite_code"]
    assert len(code) == 16

    reused = client.post(
        f"/api/projects/{project_id}/worker-invite",
        headers={"Authorization": f"Bearer {owner_token}"},
    )
    assert reused.status_code == 200
    assert reused.json()["invite_code"] == code

    forbidden = client.post(
        f"/api/projects/{project_id}/worker-invite",
        headers={"Authorization": f"Bearer {outsider_token}"},
    )
    assert forbidden.status_code == 403
