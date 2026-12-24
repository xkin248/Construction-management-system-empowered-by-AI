"""Tests for GET /api/tasks/{task_id} — the endpoint behind the worker detail page.

The worker task board previously had no way to open a task, so the whole
start → progress → complete flow was unreachable. The detail page loads one
fresh task record and relies on this endpoint returning a concrete ``progress``
(including the status-derived fallback) plus 404 for unknown ids.
"""
from datetime import datetime

from app.models import Project, Manager, Task
from app.routers.auth import mk_tok


def manager_headers(db):
    manager = Manager(
        full_name="Task Test Manager",
        email="task-test@example.com",
        password_hash="x",
        role="site_manager",
    )
    db.add(manager)
    db.commit()
    return {"Authorization": f"Bearer {mk_tok(manager.email, 'manager')}"}, manager


def make_project(db, manager_id, name="Project A"):
    p = Project(
        project_name=name,
        location_address="123 Jalan Test",
        manager_id=manager_id,
    )
    db.add(p)
    db.commit()
    db.refresh(p)
    return p


def make_task(db, project_id, status="pending", name="Task"):
    t = Task(task_name=name, project_id=project_id, status=status, priority="medium")
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


def test_get_single_task_returns_detail_with_progress(client, db):
    headers, manager = manager_headers(db)
    p = make_project(db, manager.manager_id)
    t = make_task(db, p.project_id, status="pending", name="Worker App Test Task")

    resp = client.get(f"/api/tasks/{t.task_id}", headers=headers)
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["task_id"] == t.task_id
    assert body["task_name"] == "Worker App Test Task"
    assert body["progress"] == 0  # pending derives 0

    client.put(f"/api/tasks/{t.task_id}", json={"status": "in_progress"}, headers=headers)
    resp = client.get(f"/api/tasks/{t.task_id}", headers=headers)
    assert resp.status_code == 200
    assert resp.json()["progress"] == 50  # in_progress derives 50


def test_get_single_task_404_for_unknown_id(client, db):
    headers, _ = manager_headers(db)
    resp = client.get("/api/tasks/999999", headers=headers)
    assert resp.status_code == 404


def test_manager_edits_details_and_specialty_without_changing_history(client, db):
    headers, manager = manager_headers(db)
    p = make_project(db, manager.manager_id)
    task = make_task(db, p.project_id, status='in_progress')
    task.started_at = datetime(2025, 2, 3, 9, 30)
    task.progress = 40
    task.completion_note = 'Existing evidence note'
    db.commit()

    response = client.put(f'/api/tasks/{task.task_id}', headers=headers, json={
        'task_name': 'Updated wiring', 'description': 'Floor 2',
        'project_id': p.project_id, 'priority': 'high',
        'due_date': '2025-02-10', 'trade': 'skilled worker',
        'required_specialty': 'electrical',
    })
    assert response.status_code == 200, response.text
    db.refresh(task)
    assert (task.task_name, task.description, task.priority) == ('Updated wiring', 'Floor 2', 'high')
    assert task.required_specialty == 'electrical'
    assert task.started_at == datetime(2025, 2, 3, 9, 30)
    assert task.status == 'in_progress' and task.progress == 40
    assert task.completion_note == 'Existing evidence note'

    cleared = client.put(f'/api/tasks/{task.task_id}', headers=headers, json={
        'trade': None, 'required_specialty': None,
    })
    assert cleared.status_code == 422
    cleared = client.put(f'/api/tasks/{task.task_id}', headers=headers, json={
        'trade': None, 'required_specialty': 'none',
    })
    assert cleared.status_code == 200, cleared.text
    db.refresh(task)
    assert task.trade is None and task.required_specialty == 'none'


def test_task_specialty_is_saved_on_creation_and_invalid_values_rejected(client, db):
    headers, manager = manager_headers(db)
    p = make_project(db, manager.manager_id)
    created = client.post('/api/tasks', headers=headers, json={
        'project_id': p.project_id, 'task_name': 'Install wiring',
        'required_specialty': 'electrical',
    })
    assert created.status_code == 200, created.text
    task_id = created.json()['task_id']
    assert created.json()['required_specialty'] == 'electrical'
    invalid = client.put(f'/api/tasks/{task_id}', headers=headers, json={
        'required_specialty': 'not-a-specialty',
    })
    assert invalid.status_code == 422
    assert client.get(f'/api/tasks/{task_id}', headers=headers).json()['required_specialty'] == 'electrical'
