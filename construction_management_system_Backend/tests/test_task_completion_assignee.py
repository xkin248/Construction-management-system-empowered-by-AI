"""Completion-photo responsibility; all records and photos are synthetic."""
from app.models import AttendanceLog, Manager, Project, Task, TaskWorker, Worker, WorkerNotification, TaskProgressLog
from app.routers.auth import mk_tok
from app.routers import ai_task


def headers(email, user_type):
    return {'Authorization': f'Bearer {mk_tok(email, user_type)}'}


def setup_task(db):
    manager = Manager(full_name='Owner', email='owner-photo@example.com', password_hash='x', role='site_manager')
    other_manager = Manager(full_name='Other', email='other-photo@example.com', password_hash='x', role='site_manager')
    db.add_all([manager, other_manager])
    db.flush()
    project = Project(project_name='Site', location_address='Here', manager_id=manager.manager_id)
    other_project = Project(project_name='Other', location_address='There', manager_id=other_manager.manager_id)
    db.add_all([project, other_project])
    db.flush()
    original = Worker(name='Original', email='original-photo@example.com', password_hash='x', role='worker', project_id=project.project_id)
    selected = Worker(name='Selected', email='selected-photo@example.com', password_hash='x', role='worker', project_id=project.project_id)
    outsider = Worker(name='Outsider', email='outsider-photo@example.com', password_hash='x', role='worker', project_id=other_project.project_id)
    db.add_all([original, selected, outsider])
    db.flush()
    task = Task(task_name='Finish wall', project_id=project.project_id, status='in_progress', assigned_worker_id=original.worker_id)
    db.add(task)
    db.flush()
    db.add(TaskWorker(task_id=task.task_id, worker_id=original.worker_id))
    db.commit()
    return task, original, selected, outsider


def test_designated_worker_submits_fresh_photo_then_manager_reviews(client, db, monkeypatch):
    task, original, selected, _ = setup_task(db)
    db.add(AttendanceLog(worker_id=selected.worker_id, project_id=task.project_id, status='checked_in'))
    db.add(AttendanceLog(worker_id=original.worker_id, project_id=task.project_id, status='checked_in'))
    task.progress = 40
    db.commit()
    manager = headers('owner-photo@example.com', 'manager')
    result = client.put(f'/api/tasks/{task.task_id}/completion-assignee', headers=manager, json={'worker_id': selected.worker_id})
    assert result.status_code == 200, result.text
    assert result.json()['completion_assignee_worker_id'] == selected.worker_id
    assert {x['worker_id'] for x in result.json()['assigned_workers']} == {original.worker_id, selected.worker_id}
    assert db.query(WorkerNotification).filter_by(worker_id=selected.worker_id, related_entity_id=task.task_id).count() == 1
    assert db.query(TaskProgressLog).filter_by(task_id=task.task_id, action='photo_assignment').count() == 1
    assert client.get(f'/api/tasks/{task.task_id}', headers=headers(original.email, 'worker')).json()['can_submit_completion'] is True
    assert client.get(f'/api/tasks/{task.task_id}', headers=headers(selected.email, 'worker')).json()['can_submit_completion'] is True
    assert client.post(f'/api/tasks/{task.task_id}/complete', headers=headers(selected.email, 'worker'), json={}).status_code == 400
    monkeypatch.setattr(ai_task, 'save_task_photo', lambda *args, **kwargs: 'synthetic/test.jpg')
    response = client.post(f'/api/tasks/{task.task_id}/complete', headers=headers(original.email, 'worker'), json={'photo_base64': 'photo'})
    assert response.status_code == 200, response.text
    assert response.json()['status'] == 'submitted'
    assert response.json()['progress'] == 40
    assessment = client.put(f'/api/tasks/{task.task_id}', headers=manager, json={'progress': 65, 'note': 'Needs more work'})
    assert assessment.status_code == 200, assessment.text
    assert assessment.json()['status'] == 'submitted'
    assert assessment.json()['progress'] == 65
    assert db.query(TaskProgressLog).filter_by(task_id=task.task_id, note='Needs more work').count() == 1
    assert client.put(f'/api/tasks/{task.task_id}', headers=headers(original.email, 'worker'), json={'progress': 70}).status_code == 400
    review = client.post(f'/api/tasks/{task.task_id}/review', headers=manager, json={'decision': 'approved'})
    assert review.status_code == 200, review.text
    assert review.json()['status'] == 'approved'
    assert review.json()['progress'] == 100


def test_assignment_checks_scope_and_preserves_team(client, db):
    task, original, selected, outsider = setup_task(db)
    path = f'/api/tasks/{task.task_id}/completion-assignee'
    manager = headers('owner-photo@example.com', 'manager')
    assert client.put(path, headers=headers('other-photo@example.com', 'manager'), json={'worker_id': selected.worker_id}).status_code == 200
    assert client.put(path, headers=headers(original.email, 'worker'), json={'worker_id': selected.worker_id}).status_code == 403
    assert client.put(path, headers=manager, json={'worker_id': outsider.worker_id}).status_code == 403
    assert client.put(path, headers=manager, json={}).status_code == 422
    assert client.put(path, headers=manager, json={'worker_id': selected.worker_id}).status_code == 200
    assert client.put(f'/api/tasks/{task.task_id}', headers=manager, json={'worker_ids': [original.worker_id]}).status_code == 409
    assert client.put(path, headers=manager, json={'worker_id': None}).status_code == 200
    assert client.put(f'/api/tasks/{task.task_id}', headers=manager, json={'worker_ids': [original.worker_id]}).status_code == 200

def test_rework_preserves_manager_assessment(client, db, monkeypatch):
    task, worker, _, outsider = setup_task(db)
    task.progress = 25
    db.add(AttendanceLog(worker_id=worker.worker_id, project_id=task.project_id, status='checked_in'))
    db.commit()
    monkeypatch.setattr(ai_task, 'save_task_photo', lambda *args, **kwargs: 'synthetic/test.jpg')
    worker_headers = headers(worker.email, 'worker')
    assert client.post(f'/api/tasks/{task.task_id}/complete', headers=headers(outsider.email, 'worker'), json={'photo_base64': 'photo'}).status_code == 403
    submitted = client.post(f'/api/tasks/{task.task_id}/complete', headers=worker_headers, json={'photo_base64': 'photo'})
    assert submitted.status_code == 200, submitted.text
    manager = headers('owner-photo@example.com', 'manager')
    assessed = client.put(f'/api/tasks/{task.task_id}', headers=manager, json={'progress': 60, 'note': 'Missing a section'})
    assert assessed.status_code == 200, assessed.text
    rejected = client.post(f'/api/tasks/{task.task_id}/review', headers=manager, json={'decision': 'rejected', 'reason': 'Finish the section'})
    assert rejected.status_code == 200, rejected.text
    assert rejected.json()['status'] == 'rejected'
    assert rejected.json()['progress'] == 60
