"""Regression tests for project-scoped role authorization."""

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import Project, Manager, Task, Worker, AttendanceLog, ProjectDeletionObject
from app.routers.ai import router as ai_router
from app.routers.ai_task import router as tasks_router
from app.routers.auth import mk_tok
from app.routers.common_task import router as common_task_router
from app.routers.projects import router as projects_router
from app.routers.settings_router import router as settings_router
from app.routers.workers import router as workers_router


@pytest.fixture()
def api(session_factory):
    app = FastAPI(title="authorization scope test")

    def override_get_db():
        session = session_factory()
        try:
            yield session
        finally:
            session.close()

    app.dependency_overrides[get_db] = override_get_db
    app.include_router(projects_router, prefix="/api")
    app.include_router(workers_router, prefix="/api")
    app.include_router(tasks_router, prefix="/api")
    app.include_router(settings_router, prefix="/api")
    app.include_router(common_task_router, prefix="/api")
    app.include_router(ai_router, prefix="/api")
    return TestClient(app)


@pytest.fixture()
def scoped(db):
    alpha = Manager(full_name="Alpha", email="alpha@example.com", password_hash="x", role="site_manager")
    beta = Manager(full_name="Beta", email="beta@example.com", password_hash="x", role="site_manager")
    db.add_all([alpha, beta])
    db.flush()
    project_a = Project(project_name="Alpha Site", location_address="A", manager_id=alpha.manager_id)
    project_b = Project(project_name="Beta Site", location_address="B", manager_id=beta.manager_id)
    db.add_all([project_a, project_b])
    db.flush()
    worker = Worker(name="Ali", email="ali@example.com", password_hash="x", role="worker", project_id=project_a.project_id)
    db.add(worker)
    db.flush()
    own_task = Task(task_name="Own task", project_id=project_a.project_id, assigned_worker_id=worker.worker_id)
    other_task = Task(task_name="Other task", project_id=project_a.project_id)
    db.add_all([own_task, other_task])
    db.commit()
    return {
        "alpha": {"Authorization": f"Bearer {mk_tok('alpha@example.com', 'manager')}"},
        "beta": {"Authorization": f"Bearer {mk_tok('beta@example.com', 'manager')}"},
        "worker": {"Authorization": f"Bearer {mk_tok('ali@example.com', 'worker')}"},
        "project_a": project_a.project_id,
        "project_b": project_b.project_id,
        "worker_id": worker.worker_id,
        "own_task": own_task.task_id,
        "other_task": other_task.task_id,
    }


def test_management_endpoints_require_login(api):
    assert api.get("/api/projects").status_code == 401
    assert api.get("/api/workers").status_code == 401
    assert api.get("/api/settings").status_code == 401


def test_manager_cannot_access_another_managers_project(api, scoped):
    assert api.get(f"/api/projects/{scoped['project_b']}", headers=scoped["alpha"]).status_code == 403
    assert api.get(f"/api/projects/{scoped['project_b']}/tasks", headers=scoped["alpha"]).status_code == 403
    assert api.delete(f"/api/projects/{scoped['project_b']}", headers=scoped["alpha"]).status_code == 403
    assert api.put(f"/api/tasks/{scoped['own_task']}", headers=scoped['beta'], json={'task_name': 'Unauthorized'}).status_code == 403


def test_manager_can_delete_own_empty_project_but_worker_cannot(api, scoped, db):
    project_id = scoped['project_b']
    assert api.delete(f'/api/projects/{project_id}', headers=scoped['worker']).status_code == 403
    assert api.delete(f'/api/projects/{project_id}', headers=scoped['beta']).status_code == 200
    assert db.get(Project, project_id) is None


def test_project_deletion_keeps_worker_account_but_removes_tasks(api, scoped, db):
    project_id = scoped['project_a']
    assert api.delete(f'/api/projects/{project_id}', headers=scoped['alpha']).status_code == 200
    db.expire_all()
    assert db.get(Project, project_id) is None
    assert db.get(Worker, scoped['worker_id']).project_id is None
    assert db.get(Task, scoped['own_task']) is None
    assert db.get(Project, scoped['project_b']) is not None


def test_project_deletion_queues_attendance_evidence(api, scoped, db):
    project_id = scoped['project_b']
    record = AttendanceLog(project_id=project_id, in_photo_path='private-evidence.jpg')
    db.add(record)
    db.commit()
    attendance_id = record.attendance_id
    assert api.delete(f'/api/projects/{project_id}', headers=scoped['beta']).status_code == 200
    db.expire_all()
    assert db.get(AttendanceLog, attendance_id) is None
    assert db.get(Project, project_id) is None
    assert db.query(ProjectDeletionObject).filter_by(object_key='private-evidence.jpg').count() == 1


def test_project_deletion_removes_unassigned_tasks(api, scoped, db):
    project_id = scoped['project_b']
    task = Task(task_name='Scheduled work', project_id=project_id)
    db.add(task)
    db.commit()
    task_id = task.task_id
    assert api.delete(f'/api/projects/{project_id}', headers=scoped['beta']).status_code == 200
    db.expire_all()
    assert db.get(Task, task_id) is None
    assert db.get(Project, project_id) is None


def test_worker_only_reads_and_updates_an_assigned_task(api, scoped):
    assert api.get(f"/api/tasks/{scoped['own_task']}", headers=scoped["worker"]).status_code == 200
    assert api.get(f"/api/tasks/{scoped['other_task']}", headers=scoped["worker"]).status_code == 403
    assert api.put(
        f"/api/tasks/{scoped['own_task']}",
        json={"priority": "high"},
        headers=scoped["worker"],
    ).status_code == 403


def test_worker_cannot_access_manager_management_endpoints(api, scoped):
    assert api.get("/api/workers", headers=scoped["worker"]).status_code == 403
    assert api.get("/api/settings", headers=scoped["worker"]).status_code == 403


def test_manager_dashboard_gets_three_common_task_summaries(api, scoped):
    """The default all-project dashboard scope must not fail validation."""
    response = api.get("/api/common-tasks/today", headers=scoped["alpha"])

    assert response.status_code == 200, response.text
    body = response.json()
    assert body["project_id"] is None
    assert [item["task_kind"] for item in body["tasks"]] == [
        "briefing",
        "toolbox",
        "housekeeping",
    ]
    assert all(item["project_count"] == 1 for item in body["tasks"])


def test_ai_endpoints_are_limited_to_the_managers_projects(api, scoped):
    """AI suggestions and history are project data, not a global manager tool."""
    foreign = scoped["project_b"]

    assert api.post(
        "/api/ai/tasks/analyze",
        json={"project_id": foreign, "task_name": "Install wiring"},
        headers=scoped["alpha"],
    ).status_code == 403
    assert api.post(
        "/api/ai/tasks/auto-assign",
        json={"project_id": foreign, "dry_run": True},
        headers=scoped["alpha"],
    ).status_code == 403
    assert api.get(
        f"/api/ai/projects/{foreign}/progress-prediction",
        headers=scoped["alpha"],
    ).status_code == 403
    assert api.get(
        f"/api/ai/projects/{foreign}/prediction-history",
        headers=scoped["alpha"],
    ).status_code == 403
    assert api.get(
        "/api/ai/decision-log/stats",
        params={"project_id": foreign},
        headers=scoped["alpha"],
    ).status_code == 403

    # Workers cannot use manager-only analysis even for their own project.
    assert api.post(
        "/api/ai/tasks/analyze",
        json={"project_id": scoped["project_a"], "task_name": "Install wiring"},
        headers=scoped["worker"],
    ).status_code == 403
