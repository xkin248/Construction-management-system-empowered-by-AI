"""Manager assignment starts pending tasks without inventing work progress."""
from datetime import datetime

from test_authorization_scopes import api, scoped
from app.models import Task, TaskProgressLog


def test_manual_assignment_starts_task_and_records_transition(api, scoped, db):
    tid = scoped['other_task']
    response = api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'worker_ids': [scoped['worker_id']]})
    assert response.status_code == 200, response.text
    assert response.json()['status'] == 'in_progress'
    assert response.json()['progress'] == 0
    assert response.json()['started_at'] is not None
    db.expire_all()
    log = db.query(TaskProgressLog).filter_by(task_id=tid, from_status='pending', to_status='in_progress').one()
    assert log.changed_by_name == 'Alpha'
    again = api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'worker_ids': [scoped['worker_id']]})
    assert again.status_code == 200
    assert db.query(TaskProgressLog).filter_by(task_id=tid, from_status='pending', to_status='in_progress').count() == 1
    cleared = api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'worker_ids': []})
    assert cleared.status_code == 200 and cleared.json()['status'] == 'in_progress'


def test_empty_invalid_or_unauthorized_assignment_does_not_start_task(api, scoped, db):
    tid = scoped['other_task']
    assert api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'worker_ids': []}).status_code == 200
    assert api.put(f'/api/tasks/{tid}', headers=scoped['worker'], json={'worker_ids': [scoped['worker_id']]}).status_code == 403
    assert api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'worker_ids': [999999]}).status_code in (403, 404)
    db.expire_all()
    assert db.get(Task, tid).status == 'pending'
    assert db.query(TaskProgressLog).filter_by(task_id=tid, to_status='in_progress').count() == 0


def test_create_with_worker_starts_but_keeps_planned_start_and_progress(api, scoped):
    response = api.post('/api/tasks', headers=scoped['alpha'], json={
        'project_id': scoped['project_a'], 'task_name': 'Site work',
        'worker_ids': [scoped['worker_id']], 'start_date': '2027-01-03', 'required_specialty': 'none',
    })
    assert response.status_code == 200, response.text
    assert response.json()['status'] == 'in_progress'
    assert response.json()['progress'] == 0
    assert response.json()['started_at'].startswith('2027-01-03')


def test_legacy_single_worker_assignment_and_review_status(api, scoped, db):
    tid = scoped['other_task']
    response = api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'assigned_worker_id': scoped['worker_id']})
    assert response.status_code == 200 and response.json()['status'] == 'in_progress'
    db.expire_all()
    task = db.get(Task, tid)
    task.status = 'submitted'
    task.progress = 45
    db.commit()
    response = api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={'worker_ids': [scoped['worker_id']]})
    assert response.status_code == 200, response.text
    assert response.json()['status'] == 'submitted'
    assert response.json()['progress'] == 45

def test_assignment_with_explicit_start_is_atomic_and_logged_once(api, scoped, db):
    tid = scoped['other_task']
    response = api.put(f'/api/tasks/{tid}', headers=scoped['alpha'], json={
        'worker_ids': [scoped['worker_id']], 'status': 'in_progress', 'progress': 0,
    })
    assert response.status_code == 200, response.text
    assert response.json()['status'] == 'in_progress'
    assert response.json()['progress'] == 0
    assert db.query(TaskProgressLog).filter_by(task_id=tid, from_status='pending', to_status='in_progress').count() == 1
