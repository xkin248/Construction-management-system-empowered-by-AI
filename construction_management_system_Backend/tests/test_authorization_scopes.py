"""Regression tests for project-scoped role authorization."""

from datetime import date, datetime, timedelta

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from app.database import get_db
from app.models import (
    AttendanceLog,
    CommonTaskInstance,
    File,
    FileLink,
    Manager,
    PredictionHistory,
    Project,
    ProjectDeletionObject,
    Task,
    Worker,
)
from app.routers.ai import router as ai_router
from app.routers.ai_task import router as tasks_router
from app.routers.auth import mk_tok
from app.routers.attendance import router as attendance_router
from app.routers.common_task import router as common_task_router
from app.routers.files import router as files_router
from app.routers.inspection import router as inspection_router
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
    app.include_router(files_router, prefix="/api")
    app.include_router(inspection_router, prefix="/api")
    app.include_router(attendance_router, prefix="/api")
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


def test_managers_share_projects_and_tasks(api, scoped):
    assert api.get(f"/api/projects/{scoped['project_b']}", headers=scoped["alpha"]).status_code == 200
    assert api.get(f"/api/projects/{scoped['project_b']}/tasks", headers=scoped["alpha"]).status_code == 200
    assert api.put(f"/api/tasks/{scoped['own_task']}", headers=scoped['beta'], json={'task_name': 'Shared'}).status_code == 200
    assert api.delete(f"/api/projects/{scoped['project_b']}", headers=scoped["alpha"]).status_code == 200


def test_managers_share_roster_and_dashboard_matches_attendance(api, scoped, db):
    beta = db.query(Manager).filter_by(email='beta@example.com').one()
    unassigned = Worker(name='Unassigned', email='unassigned-shared@example.com',
                        password_hash='x', role='worker', owner_manager_id=beta.manager_id)
    db.add(unassigned)
    db.add(AttendanceLog(worker_id=scoped['worker_id'], project_id=scoped['project_a'],
                         status='checked_in', check_in_time=datetime.utcnow()))
    db.commit()

    for manager in ('alpha', 'beta'):
        headers = scoped[manager]
        dashboard = api.get('/api/dashboard/kpi', headers=headers)
        attendance = api.get('/api/attendance/today', headers=headers)
        workers = api.get('/api/workers', headers=headers)
        projects = api.get('/api/projects', headers=headers)
        tasks = api.get('/api/tasks', headers=headers)
        assert all(response.status_code == 200 for response in
                   (dashboard, attendance, workers, projects, tasks))
        assert dashboard.json()['total_workers'] == attendance.json()['total'] == len(workers.json()) == 2
        assert any(row['worker_id'] == scoped['worker_id'] and row['today_status'] in ('present', 'late')
                   for row in attendance.json()['rows'])
        assert api.get(f"/api/attendance/worker/{scoped['worker_id']}/today", headers=headers).status_code == 200
        assert {item['worker_id'] for item in workers.json()} == {
            scoped['worker_id'], unassigned.worker_id,
        }
        assert {item['project_id'] for item in projects.json()} == {
            scoped['project_a'], scoped['project_b'],
        }
        assert {item['task_id'] for item in tasks.json()} == {
            scoped['own_task'], scoped['other_task'],
        }
    assert api.get('/api/dashboard/kpi', headers=scoped['worker']).status_code == 403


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


def test_manager_can_read_worker_common_task_summaries(api, scoped):
    """The default all-project dashboard scope must not fail validation."""
    response = api.get("/api/common-tasks/today", headers=scoped["alpha"])

    assert response.status_code == 200, response.text
    body = response.json()
    assert body["project_id"] is None
    assert [item["task_kind"] for item in body["tasks"]] == [
        "toolbox",
        "toolbox_return",
        "housekeeping",
    ]
    assert all(item["project_count"] == 2 for item in body["tasks"])


def test_daily_job_completion_is_catalogued_in_project_files(api, scoped, monkeypatch, db):
    """A worker's evidence appears in Files without becoming editable media."""
    import app.routers.common_task as common_task_module

    worker = db.get(Worker, scoped["worker_id"])
    worker.trade = "foreman"
    db.add(AttendanceLog(worker_id=worker.worker_id, project_id=scoped["project_a"],
                         status="checked_in", check_in_time=datetime.utcnow()))
    db.commit()
    monkeypatch.setattr(
        common_task_module,
        "save_common_task_photo",
        lambda *_args, **_kwargs: "common_task/1/housekeeping/w1/done_1.jpg",
    )

    today = api.get(
        f"/api/common-tasks/today?project_id={scoped['project_a']}",
        headers=scoped["worker"],
    )
    assert today.status_code == 200, today.text
    task_id = next(
        row["instance_id"] for row in today.json()["tasks"]
        if row["task_kind"] == "housekeeping"
    )

    completed = api.post(
        f"/api/common-tasks/{task_id}/complete",
        headers=scoped["worker"],
        json={"photo_base64": "/9j/"},
    )
    assert completed.status_code == 200, completed.text

    files = api.get(
        f"/api/files?project_id={scoped['project_a']}", headers=scoped["alpha"]
    )
    assert files.status_code == 200, files.text
    assert len(files.json()) == 1
    evidence = files.json()[0]
    assert evidence["file_category"] == "daily_site_photo"
    assert evidence["mime_type"] == "image/jpeg"
    assert evidence["file_path"] == "common_task/1/housekeeping/w1/done_1.jpg"

    db_file = db.get(File, evidence["file_id"])
    assert db_file is not None
    assert db.query(FileLink).filter_by(
        file_id=db_file.file_id,
        entity_type="common_task_instance",
        entity_id=task_id,
    ).count() == 1
    assert api.put(
        f"/api/files/{db_file.file_id}",
        headers=scoped["alpha"],
        json={"original_name": "edited.jpg"},
    ).status_code == 409
    assert api.delete(
        f"/api/files/{db_file.file_id}", headers=scoped["alpha"]
    ).status_code == 409

    monkeypatch.setattr(
        common_task_module,
        "save_common_task_photo",
        lambda *_args, **_kwargs: "common_task/1/housekeeping/w1/done_2.jpg",
    )
    retaken = api.post(
        f"/api/common-tasks/{task_id}/complete",
        headers=scoped["worker"],
        json={"photo_base64": "/9j/"},
    )
    assert retaken.status_code == 200, retaken.text
    db.expire_all()
    assert db.query(File).filter_by(project_id=scoped["project_a"]).count() == 1
    assert db.get(File, db_file.file_id).file_path.endswith("done_2.jpg")


def test_retired_briefing_is_not_generated_or_completed_but_evidence_remains(api, scoped, db):
    pending = CommonTaskInstance(
        project_id=scoped['project_a'], task_kind='briefing',
        work_date=date.today(), status='pending',
    )
    completed = CommonTaskInstance(
        project_id=scoped['project_a'], task_kind='briefing',
        work_date=date.today() - timedelta(days=1), status='done',
        photo_path='common_task/old/photo.jpg', completed_by=scoped['worker_id'],
    )
    db.add_all([pending, completed])
    db.commit()
    today = api.get(
        f"/api/common-tasks/today?project_id={scoped['project_a']}",
        headers=scoped['worker'],
    )
    assert today.status_code == 200
    assert [row['task_kind'] for row in today.json()['tasks']] == ['toolbox', 'toolbox_return', 'housekeeping']
    active_id = today.json()['tasks'][0]['instance_id']
    assert api.post(
        f'/api/common-tasks/{active_id}/complete',
        headers=scoped['alpha'], json={'photo_base64': '/9j/'},
    ).status_code == 403
    tomorrow = (date.today() + timedelta(days=1)).isoformat()
    future = api.get(
        f"/api/common-tasks/today?project_id={scoped['project_a']}&work_date={tomorrow}",
        headers=scoped['worker'],
    )
    assert future.status_code == 200
    assert [row['task_kind'] for row in future.json()['tasks']] == ['toolbox', 'toolbox_return', 'housekeeping']
    assert api.post(
        f'/api/common-tasks/{pending.instance_id}/complete',
        headers=scoped['worker'], json={'photo_base64': '/9j/'},
    ).status_code == 410
    assert api.post(
        f'/api/common-tasks/{pending.instance_id}/complete',
        headers=scoped['alpha'], json={'photo_base64': '/9j/'},
    ).status_code == 403
    history = api.get(
        f"/api/common-tasks?project_id={scoped['project_a']}",
        headers=scoped['alpha'],
    )
    assert history.status_code == 200
    ids = {row['instance_id'] for row in history.json()}
    assert completed.instance_id in ids
    assert pending.instance_id not in ids
    db.expire_all()
    assert db.get(CommonTaskInstance, completed.instance_id).photo_path == 'common_task/old/photo.jpg'
    assert db.get(CommonTaskInstance, pending.instance_id).status == 'pending'


def test_managers_can_share_project_foremen_for_inspections(api, scoped, db):
    worker = db.get(Worker, scoped["worker_id"])
    worker.trade = "foreman"
    db.commit()

    candidates = api.get(
        f"/api/inspections/foremen?project_id={scoped['project_a']}",
        headers=scoped["alpha"],
    )
    assert candidates.status_code == 200, candidates.text
    assert candidates.json() == [
        {
            "worker_id": worker.worker_id,
            "name": worker.name,
            "trade": "foreman",
            "trade_level": "foreman",
            "phone": worker.phone,
        }
    ]

    denied = api.put(
        f"/api/inspections/roster?project_id={scoped['project_a']}",
        headers=scoped["worker"],
        json={"worker_ids": [worker.worker_id]},
    )
    assert denied.status_code == 403
    assigned = api.put(
        f"/api/inspections/roster?project_id={scoped['project_a']}",
        headers=scoped["alpha"],
        json={"worker_ids": [worker.worker_id]},
    )
    assert assigned.status_code == 200, assigned.text
    assert assigned.json()[0]["worker_id"] == worker.worker_id
    assert api.get(
        f"/api/inspections/foremen?project_id={scoped['project_a']}",
        headers=scoped["beta"],
    ).status_code == 200


def test_inspection_roster_selects_managed_workers_and_adds_project_membership(api, scoped, db):
    from app.models import ProjectWorker

    alpha = db.query(Manager).filter_by(email='alpha@example.com').one()
    beta = db.query(Manager).filter_by(email='beta@example.com').one()
    other_site = Project(project_name='Other Alpha Site', location_address='A2', manager_id=alpha.manager_id)
    db.add(other_site)
    db.flush()
    owned = Worker(name='Sam', email='sam@example.com', password_hash='x', role='worker',
                   trade='foreman', project_id=other_site.project_id, owner_manager_id=alpha.manager_id)
    foreign = Worker(name='Foreign', email='foreign@example.com', password_hash='x', role='worker',
                     trade='foreman', project_id=scoped['project_b'], owner_manager_id=beta.manager_id)
    second = Worker(name='Rina', email='rina@example.com', password_hash='x', role='worker',
                    trade='foreman', project_id=other_site.project_id, owner_manager_id=alpha.manager_id)
    db.add_all([owned, foreign, second])
    db.flush()
    original_task = Task(task_name='Existing work', project_id=other_site.project_id,
                         assigned_worker_id=owned.worker_id, status='in_progress', progress=40)
    db.add(original_task)
    db.commit()
    pid = scoped['project_a']
    endpoint = f'/api/inspections/roster?project_id={pid}'
    candidates = api.get(f'/api/inspections/foremen?project_id={pid}', headers=scoped['alpha'])
    assert candidates.status_code == 200
    candidate_ids = {row['worker_id'] for row in candidates.json()}
    assert owned.worker_id in candidate_ids
    assert foreign.worker_id in candidate_ids
    assert scoped['worker_id'] not in candidate_ids
    attendance = api.get('/api/attendance/today', headers=scoped['alpha'])
    assert attendance.status_code == 200
    attendance_foremen = {
        row['worker_id'] for row in attendance.json()['rows']
        if row['trade'] == 'foreman'
    }
    assert owned.worker_id in attendance_foremen
    assert foreign.worker_id in attendance_foremen
    assert api.get(f'/api/inspections/foremen?project_id={pid}', headers=scoped['worker']).status_code == 403

    rejected = api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [999999]})
    assert rejected.status_code == 422
    db.expire_all()
    assert db.get(ProjectWorker, (pid, owned.worker_id)) is None
    assert api.get(endpoint, headers=scoped['alpha']).json() == []
    invalid_skill = api.put(endpoint, headers=scoped['alpha'],
                            json={'worker_ids': [scoped['worker_id']]})
    assert invalid_skill.status_code == 422
    too_many = api.put(endpoint, headers=scoped['alpha'],
                       json={'worker_ids': [owned.worker_id, second.worker_id]})
    assert too_many.status_code == 422
    db.expire_all()
    assert db.get(ProjectWorker, (pid, owned.worker_id)) is None

    assigned = api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [owned.worker_id]})
    assert assigned.status_code == 200, assigned.text
    assert [row['worker_id'] for row in assigned.json()] == [owned.worker_id]
    assert api.put(endpoint, headers=scoped['alpha'],
                   json={'worker_ids': [owned.worker_id, second.worker_id]}).status_code == 422
    assert [row['worker_id'] for row in api.get(endpoint, headers=scoped['alpha']).json()] == [owned.worker_id]
    db.expire_all()
    assert db.get(ProjectWorker, (pid, owned.worker_id)) is not None
    assert db.get(Worker, owned.worker_id).trade == 'foreman'
    assert db.get(Worker, owned.worker_id).project_id == other_site.project_id
    worker_headers = {'Authorization': f"Bearer {mk_tok('sam@example.com', 'worker')}"}
    projects = api.get('/api/projects', headers=worker_headers)
    assert projects.status_code == 200
    assert {p['project_id'] for p in projects.json()} >= {pid, other_site.project_id}
    previous_work = api.get(f'/api/projects/{other_site.project_id}/tasks', headers=worker_headers)
    assert previous_work.status_code == 200
    assert any(row['task_id'] == original_task.task_id for row in previous_work.json())
    db.expire_all()
    assert db.get(Task, original_task.task_id).assigned_worker_id == owned.worker_id
    assert db.get(Task, original_task.task_id).status == 'in_progress'
    assert db.get(Task, original_task.task_id).progress == 40
    daily = api.get(f'/api/common-tasks/today?project_id={pid}', headers=worker_headers)
    assert daily.status_code == 200, daily.text
    inspection = [item for item in daily.json()['tasks'] if item['task_kind'] == 'inspection']
    assert len(inspection) == 1
    assert inspection[0]['worker_id'] == owned.worker_id
    assert api.put(endpoint, headers=worker_headers, json={'worker_ids': [owned.worker_id]}).status_code == 403
    assert api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': []}).status_code == 200
    db.expire_all()
    assert db.get(ProjectWorker, (pid, owned.worker_id)) is not None
    assert db.get(CommonTaskInstance, inspection[0]['instance_id']) is not None
    after_removal = api.get(f'/api/common-tasks/today?project_id={pid}', headers=worker_headers)
    assert all(item['task_kind'] != 'inspection' for item in after_removal.json()['tasks'])


def test_all_managers_see_and_assign_registered_foremen(api, scoped, db):
    from app.models import ProjectWorker

    beta = db.query(Manager).filter_by(email='beta@example.com').one()
    unassigned = Worker(name='Registered Foreman', email='registered@example.com',
                        password_hash='x', role='worker', trade='foreman')
    foreign = Worker(name='Other Foreman', email='other-foreman@example.com',
                     password_hash='x', role='worker', trade='foreman',
                     project_id=scoped['project_b'], owner_manager_id=beta.manager_id)
    ordinary = Worker(name='Registered Worker', email='registered-worker@example.com',
                      password_hash='x', role='worker', trade='skilled worker')
    db.add_all([unassigned, foreign, ordinary])
    db.commit()
    endpoint = f"/api/inspections/roster?project_id={scoped['project_a']}"
    for actor, project in [('alpha', scoped['project_a']), ('beta', scoped['project_b'])]:
        workers = api.get('/api/workers', headers=scoped[actor])
        assert workers.status_code == 200
        assert {unassigned.worker_id, foreign.worker_id, ordinary.worker_id} <= {w['worker_id'] for w in workers.json()}
        assert api.get(f'/api/workers/{unassigned.worker_id}', headers=scoped[actor]).status_code == 200
        attendance = api.get('/api/attendance/today', headers=scoped[actor])
        assert attendance.status_code == 200
        assert {unassigned.worker_id, foreign.worker_id, ordinary.worker_id} <= {w['worker_id'] for w in attendance.json()['rows']}
        candidates = api.get(f'/api/inspections/foremen?project_id={project}', headers=scoped[actor])
        assert candidates.status_code == 200
        ids = {w['worker_id'] for w in candidates.json()}
        assert {unassigned.worker_id, foreign.worker_id} <= ids
        assert ordinary.worker_id not in ids

    for worker in (unassigned, foreign):
        response = api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [worker.worker_id]})
        assert response.status_code == 200, response.text
        assert response.json()[0]['worker_id'] == worker.worker_id
        db.expire_all()
        assert db.get(ProjectWorker, (scoped['project_a'], worker.worker_id)) is not None
    assert db.get(Worker, unassigned.worker_id).project_id == scoped['project_a']
    assert db.get(Worker, foreign.worker_id).project_id == scoped['project_b']
    assert db.get(Worker, foreign.worker_id).owner_manager_id == beta.manager_id
    assert api.get(f"/api/inspections/foremen?project_id={scoped['project_b']}", headers=scoped['alpha']).status_code == 200
    assert api.put(endpoint, headers=scoped['worker'], json={'worker_ids': [foreign.worker_id]}).status_code == 403
    assert api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [ordinary.worker_id]}).status_code == 422


def test_inspection_roster_preserves_existing_non_foreman_until_explicitly_removed(api, scoped, db):
    from app.models import InspectionWorker

    worker = db.get(Worker, scoped['worker_id'])
    worker.trade = 'skilled worker'
    db.add(InspectionWorker(project_id=scoped['project_a'], worker_id=worker.worker_id, is_active=True))
    db.commit()
    endpoint = f"/api/inspections/roster?project_id={scoped['project_a']}"
    retained = api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [worker.worker_id]})
    assert retained.status_code == 200
    assert [row['worker_id'] for row in retained.json()] == [worker.worker_id]
    assert api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': []}).status_code == 200
    assert api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [worker.worker_id]}).status_code == 422


def test_existing_multiple_inspection_assignees_are_kept_until_manager_selects_one(api, scoped, db):
    from app.models import InspectionWorker

    manager = db.query(Manager).filter_by(email='alpha@example.com').one()
    first = db.get(Worker, scoped['worker_id'])
    first.trade = 'foreman'
    second = Worker(name='Second', email='second@example.com', password_hash='x', role='worker',
                    trade='foreman', project_id=scoped['project_a'], owner_manager_id=manager.manager_id)
    db.add(second)
    db.flush()
    db.add_all([
        InspectionWorker(project_id=scoped['project_a'], worker_id=first.worker_id, is_active=True),
        InspectionWorker(project_id=scoped['project_a'], worker_id=second.worker_id, is_active=True),
    ])
    db.commit()
    endpoint = f"/api/inspections/roster?project_id={scoped['project_a']}"
    assert len(api.get(endpoint, headers=scoped['alpha']).json()) == 2
    assert api.put(endpoint, headers=scoped['alpha'],
                   json={'worker_ids': [first.worker_id, second.worker_id]}).status_code == 422
    assert len(api.get(endpoint, headers=scoped['alpha']).json()) == 2
    selected = api.put(endpoint, headers=scoped['alpha'], json={'worker_ids': [second.worker_id]})
    assert selected.status_code == 200
    assert [row['worker_id'] for row in selected.json()] == [second.worker_id]
    history = api.get(endpoint + '&include_inactive=true', headers=scoped['alpha']).json()
    assert {row['worker_id']: row['is_active'] for row in history} == {
        first.worker_id: False, second.worker_id: True,
    }


def test_active_ai_endpoints_are_shared_between_managers(api, scoped):
    """All managers can use active AI allocation tools for the shared project pool."""
    foreign = scoped["project_b"]

    assert api.post(
        "/api/ai/tasks/analyze",
        json={"project_id": foreign, "task_name": "Install wiring"},
        headers=scoped["alpha"],
    ).status_code == 200
    assert api.post(
        "/api/ai/tasks/auto-assign",
        json={"project_id": foreign, "dry_run": True},
        headers=scoped["alpha"],
    ).status_code == 200
    assert api.get(
        f"/api/ai/projects/{foreign}/progress-prediction",
        headers=scoped["alpha"],
    ).status_code == 410
    assert api.get(
        f"/api/ai/projects/{foreign}/prediction-history",
        headers=scoped["alpha"],
    ).status_code == 410
    assert api.get(
        "/api/ai/decision-log/stats",
        params={"project_id": foreign},
        headers=scoped["alpha"],
    ).status_code == 200

    # Workers cannot use manager-only analysis even for their own project.
    assert api.post(
        "/api/ai/tasks/analyze",
        json={"project_id": scoped["project_a"], "task_name": "Install wiring"},
        headers=scoped["worker"],
    ).status_code == 403


def test_retired_prediction_endpoints_preserve_historical_rows(api, scoped, db):
    db.add(PredictionHistory(project_id=scoped["project_a"], predicted_progress=42.0))
    db.commit()

    for path in ("progress-prediction", "prediction-history"):
        response = api.get(
            f"/api/ai/projects/{scoped['project_a']}/{path}",
            headers=scoped["alpha"],
        )
        assert response.status_code == 410
        assert "retired" in response.json()["detail"].lower()

    assert db.query(PredictionHistory).filter_by(
        project_id=scoped["project_a"]
    ).count() == 1


def test_attendance_time_fields_are_not_exposed_or_applied(api, scoped):
    payload = {
        "company_name": "BuildSmart",
        "check_in_start": "00:00",
        "check_in_end": "00:01",
        "break_start": "00:00",
    }
    updated = api.put("/api/settings", headers=scoped["alpha"], json=payload)
    assert updated.status_code == 200, updated.text
    body = updated.json()
    assert body["company_name"] == "BuildSmart"
    assert not {"check_in_start", "check_in_end", "check_out_start", "check_out_end", "break_start", "break_end"} & set(body)

    changed = api.put("/api/settings", headers=scoped["alpha"], json={"company_name": "Custom name"})
    assert changed.status_code == 200
    legacy = api.put("/api/settings", headers=scoped["alpha"], json={"check_in_start": "01:00"})
    assert legacy.status_code == 200
    assert legacy.json()["company_name"] == "Custom name"


def test_project_attendance_defaults_are_independent_and_manager_only(api, scoped, db):
    from app.routers.attendance import _today_start

    a = scoped["project_a"]
    b = scoped["project_b"]
    path = f"/api/attendance/projects/{a}/defaults"
    other = f"/api/attendance/projects/{b}/defaults"
    headers = scoped["alpha"]
    defaults = {'check_in_start': '07:00', 'check_in_end': '07:30', 'break_start': '12:00', 'break_end': '13:00', 'check_out_start': '17:00', 'check_out_end': '18:00'}
    assert api.get(path, headers=headers).json() == defaults
    valid = dict(defaults, check_in_end="09:00", check_out_end="19:00")
    assert api.put(path, json=valid, headers=scoped["worker"]).status_code == 403
    for invalid in (dict(valid, check_in_start="25:00"), dict(valid, break_end="11:00"),
                    dict(valid, check_in_end="12:01"), dict(valid, check_out_end="17:00")):
        assert api.put(path, json=invalid, headers=headers).status_code == 422
    response = api.put(path, json=valid, headers=headers)
    assert response.status_code == 200, response.text
    assert api.get(path, headers=headers).json() == valid
    assert api.get(other, headers=headers).json() == defaults

    start = _today_start()
    db.add(AttendanceLog(
        worker_id=scoped["worker_id"], project_id=a, status="checked_out",
        check_in_time=start + timedelta(hours=8),
        check_out_time=start + timedelta(hours=16),
    ))
    db.commit()
    summary = api.get(f"/api/attendance/today?project_id={a}", headers=headers)
    assert summary.status_code == 200, summary.text
    worker = next(r for r in summary.json()["rows"] if r["worker_id"] == scoped["worker_id"])
    assert worker["today_status"] == "present"
    assert worker["early_checkout"] is True
