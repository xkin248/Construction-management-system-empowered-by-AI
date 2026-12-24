"""One-click assignment in isolated SQLite; never calls an external AI API."""
import pytest
from datetime import datetime
from test_authorization_scopes import api, scoped
from app.models import AIDecisionLog, AttendanceLog, Project, Task, Worker


def _workers(db, project_id, count, specialty='electrical', trade='skilled worker'):
    for n in range(count):
        db.add(Worker(name=f'Worker {project_id}-{specialty}-{trade}-{n}',
                      email=f'{project_id}-{specialty}-{trade.replace(" ", "")}-{n}@example.test',
                      trade=trade, specialties=[specialty], project_id=project_id))
    db.commit()


def _task(api, scoped, count=2, title='Install electrical wiring', **kwargs):
    payload = {'project_id': scoped['project_a'], 'task_name': title,
               'description': 'Install wiring', 'trade': 'skilled worker',
               'required_workers': count, 'required_specialty': 'electrical', **kwargs}
    response = api.post('/api/tasks', json=payload, headers=scoped['alpha'])
    assert response.status_code == 200, response.text
    return response.json()


def test_match_uses_title_description_level_specialty_and_project(api, scoped, db):
    _workers(db, scoped['project_a'], 2)
    _workers(db, scoped['project_a'], 1, 'plumbing')
    _workers(db, scoped['project_a'], 1, 'electrical', 'general worker')
    _workers(db, scoped['project_b'], 1)
    response = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'skilled worker',
        'auto_select': 'true', 'required_specialty': 'electrical',
    }, json={'task_name': 'Install wiring', 'description': 'Electrical wiring'}, headers=scoped['alpha'])
    assert response.status_code == 200
    rows = response.json()
    assert len(rows) == 2
    assert all(r['trade'] == 'skilled worker' for r in rows)


def test_any_level_infers_trade_from_title_and_uses_attendance_roster(api, scoped, db):
    _workers(db, scoped['project_a'], 1, 'electrical')
    _workers(db, scoped['project_a'], 1, 'plumbing')
    _workers(db, scoped['project_a'], 1, 'none', 'general worker')
    response = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'any', 'auto_select': 'true',
        'required_specialty': 'none',
    }, json={'task_name': 'Electric wiring', 'description': 'Install cables'}, headers=scoped['alpha'])
    assert response.status_code == 200, response.text
    ids = [row['worker_id'] for row in response.json()]
    electrical = db.query(Worker).filter(Worker.email.like('%electrical-skilledworker%')).one()
    assert ids == [electrical.worker_id]
    created = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Electric wiring', 'trade': None,
        'required_workers': 1, 'required_specialty': 'none', 'worker_ids': ids, 'auto_assignment': True,
    }, headers=scoped['alpha'])
    assert created.status_code == 200, created.text


def test_none_specialty_with_trade_word_selects_semi_and_matching_skilled(api, scoped, db):
    _workers(db, scoped['project_a'], 1, 'electrical')
    _workers(db, scoped['project_a'], 1, 'none', 'general worker')
    _workers(db, scoped['project_a'], 1, 'none', 'semi skilled worker')
    present = db.query(Worker).filter(Worker.trade == 'general worker').one()
    db.add(AttendanceLog(project_id=scoped['project_a'], worker_id=present.worker_id,
                         status='checked_in', check_in_time=datetime.utcnow()))
    db.commit()
    result = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'any',
        'required_specialty': 'none', 'auto_select': 'true',
    }, json={'task_name': 'Electric support'}, headers=scoped['alpha'])
    assert result.status_code == 200, result.text
    assert [r['trade'] for r in result.json()] == ['semi skilled worker', 'skilled worker']
    created = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Electric support', 'trade': None,
        'required_specialty': 'none', 'required_workers': 2,
    }, headers=scoped['alpha'])
    assert created.status_code == 200, created.text
    assigned = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [created.json()['task_id']], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert assigned.status_code == 200, assigned.text
    ids = assigned.json()['assignments'][0]['assigned_worker_ids']
    assert [db.get(Worker, wid).trade for wid in ids] == ['semi skilled worker', 'skilled worker']


def test_specialty_is_required_for_task_and_auto_match(api, scoped, db):
    missing = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Plumber', 'required_workers': 1,
    }, headers=scoped['alpha'])
    assert missing.status_code == 422
    null = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Plumber', 'required_workers': 1,
        'required_specialty': None,
    }, headers=scoped['alpha'])
    assert null.status_code == 422
    preview = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'any', 'auto_select': 'true',
    }, json={'task_name': 'Plumber'}, headers=scoped['alpha'])
    assert preview.status_code == 422
    legacy = Task(project_id=scoped['project_a'], task_name='Plumber',
                  required_workers=1, required_specialty=None, status='pending')
    db.add(legacy)
    db.commit()
    skipped = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [legacy.task_id], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert skipped.status_code == 200
    assert skipped.json()['assignments'][0]['skipped'] is True
    assert 'specialty' in skipped.json()['assignments'][0]['skip_reason'].lower()


def test_plumber_none_finds_semi_support_and_plumbing_specialist(api, scoped, db):
    _workers(db, scoped['project_a'], 1, 'none', 'general worker')
    _workers(db, scoped['project_a'], 1, 'none', 'semi skilled worker')
    _workers(db, scoped['project_a'], 1, 'plumbing', 'skilled worker')
    _workers(db, scoped['project_a'], 1, 'electrical', 'skilled worker')
    semi = db.query(Worker).filter(Worker.trade == 'semi skilled worker').one()
    db.add(AttendanceLog(project_id=scoped['project_a'], worker_id=semi.worker_id,
                         status='checked_in', check_in_time=datetime.utcnow()))
    db.commit()
    result = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'any',
        'required_specialty': 'none', 'auto_select': 'true',
    }, json={'task_name': 'Plumber'}, headers=scoped['alpha'])
    assert result.status_code == 200, result.text
    assert [r['trade'] for r in result.json()] == ['semi skilled worker', 'skilled worker']
    ids = [r['worker_id'] for r in result.json()]
    created = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Plumber', 'trade': None,
        'required_specialty': 'none', 'required_workers': 2,
        'worker_ids': ids, 'auto_assignment': True,
    }, headers=scoped['alpha'])
    assert created.status_code == 200, created.text
    skilled = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'skilled worker',
        'required_specialty': 'none', 'auto_select': 'true',
    }, json={'task_name': 'Plumber'}, headers=scoped['alpha'])
    assert [r['trade'] for r in skilled.json()] == ['skilled worker']
    existing = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Plumber', 'trade': None,
        'required_specialty': 'none', 'required_workers': 2,
    }, headers=scoped['alpha'])
    assert existing.status_code == 200, existing.text
    assigned = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [existing.json()['task_id']], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert assigned.status_code == 200, assigned.text
    assert set(assigned.json()['assignments'][0]['assigned_worker_ids']) == set(ids)


def test_none_without_trade_keyword_still_prefers_general_and_semi(api, scoped, db):
    _workers(db, scoped['project_a'], 1, 'none', 'general worker')
    _workers(db, scoped['project_a'], 1, 'none', 'semi skilled worker')
    _workers(db, scoped['project_a'], 1, 'electrical', 'skilled worker')
    result = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'any',
        'required_specialty': 'none', 'auto_select': 'true',
    }, json={'task_name': 'Clean the site'}, headers=scoped['alpha'])
    assert result.status_code == 200, result.text
    assert [r['trade'] for r in result.json()[:2]] == ['general worker', 'semi skilled worker']


def test_semi_skilled_support_can_match_electrical_without_a_specialty_field(api, scoped, db):
    _workers(db, scoped['project_a'], 1, 'none', 'semi skilled worker')
    result = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'semi skilled worker',
        'required_specialty': 'electrical', 'auto_select': 'true',
    }, json={'task_name': 'Electric'}, headers=scoped['alpha'])
    assert result.status_code == 200, result.text
    assert len(result.json()) == 1
    assert 'support worker' in result.json()[0]['reason']
    task = _task(api, scoped, count=1, title='Electric', trade='semi skilled worker',
                 required_specialty='electrical')
    assigned = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [task['task_id']], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert assigned.status_code == 200, assigned.text
    assert len(assigned.json()['assignments'][0]['assigned_worker_ids']) == 1


def test_auto_assign_uses_saved_count_above_three(api, scoped, db):
    _workers(db, scoped['project_a'], 7)
    task = _task(api, scoped, count=6)
    assert task['required_workers'] == 6
    response = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [task['task_id']],
        'top_k': 3, 'dry_run': False, 'same_project_only': True,
    }, headers=scoped['alpha'])
    assert response.status_code == 200, response.text
    result = response.json()['assignments'][0]
    assert result['skipped'] is False
    assert len(result['assigned_worker_ids']) == 6
    db.expire_all()
    assert len(db.get(Task, task['task_id']).task_workers) == 6


def test_auto_assign_does_not_replace_existing_workers(api, scoped, db):
    _workers(db, scoped['project_a'], 3)
    task = _task(api, scoped, count=2, worker_ids=[scoped['worker_id']])
    response = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [task['task_id']], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert response.status_code == 200
    assert response.json()['assignments'][0]['skipped'] is True
    db.expire_all()
    assert db.get(Task, task['task_id']).worker_ids == [scoped['worker_id']]


def test_insufficient_workers_and_conflicting_specialty_do_not_assign(api, scoped, db):
    _workers(db, scoped['project_a'], 1)
    task = _task(api, scoped, count=2)
    response = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [task['task_id']], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert response.json()['assignments'][0]['skipped'] is True
    db.expire_all()
    assert db.get(Task, task['task_id']).worker_ids == []
    conflict = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'skilled worker',
        'required_specialty': 'plumbing', 'auto_select': 'true',
    }, json={'task_name': 'Electrical wiring'}, headers=scoped['alpha'])
    assert conflict.status_code == 422


def test_saved_count_draws_from_manager_attendance_across_projects(api, scoped, db):
    db.get(Project, scoped['project_b']).manager_id = db.get(Project, scoped['project_a']).manager_id
    db.commit()
    _workers(db, scoped['project_a'], 1)
    _workers(db, scoped['project_b'], 3)
    task = _task(api, scoped, count=2)
    response = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': scoped['project_a'], 'task_ids': [task['task_id']],
        'dry_run': False, 'same_project_only': False,
    }, headers=scoped['alpha'])
    assert response.status_code == 200
    result = response.json()['assignments'][0]
    assert result['skipped'] is False
    assert len(result['assigned_worker_ids']) == 2
    db.expire_all()
    assert set(db.get(Task, task['task_id']).worker_ids) == set(result['assigned_worker_ids'])
    assert any(db.get(Worker, wid).project_id == scoped['project_b'] for wid in result['assigned_worker_ids'])


def test_worker_cannot_request_auto_assignment(api, scoped):
    response = api.post('/api/ai/tasks/match', params={
        'project_id': scoped['project_a'], 'required_trade': 'general worker',
        'auto_select': 'true',
    }, json={'task_name': 'Cleanup'}, headers=scoped['worker'])
    assert response.status_code == 403


def test_saving_auto_picks_revalidates_and_logs_decision(api, scoped, db):
    _workers(db, scoped['project_a'], 2)
    ids = [w.worker_id for w in db.query(Worker).filter(
        Worker.project_id == scoped['project_a'], Worker.trade == 'skilled worker').all()]
    task = _task(api, scoped, count=2, worker_ids=ids, auto_assignment=True)
    assert sorted(w['worker_id'] for w in task['assigned_workers']) == sorted(ids)
    log = db.query(AIDecisionLog).filter_by(task_id=task['task_id'], stage='auto_assign').one()
    assert log.source == 'rule'
    assert log.confidence is None


def test_changed_worker_and_existing_crew_block_stale_auto_picks(api, scoped, db):
    _workers(db, scoped['project_a'], 2)
    ids = [w.worker_id for w in db.query(Worker).filter(
        Worker.project_id == scoped['project_a'], Worker.trade == 'skilled worker').all()]
    task = _task(api, scoped, count=2)
    db.get(Worker, ids[0]).project_id = scoped['project_b']
    db.commit()
    payload = {'worker_ids': ids, 'auto_assignment': True}
    response = api.put(f"/api/tasks/{task['task_id']}", json=payload, headers=scoped['alpha'])
    assert response.status_code == 409
    db.expire_all()
    assert db.get(Task, task['task_id']).worker_ids == []
    db.get(Worker, ids[0]).project_id = scoped['project_a']
    db.commit()
    manual = api.put(f"/api/tasks/{task['task_id']}",
                     json={'worker_ids': [ids[0]]}, headers=scoped['alpha'])
    assert manual.status_code == 200
    response = api.put(f"/api/tasks/{task['task_id']}", json=payload, headers=scoped['alpha'])
    assert response.status_code == 409
    db.expire_all()
    assert db.get(Task, task['task_id']).worker_ids == [ids[0]]


@pytest.mark.parametrize('value', [0, 21, -1, True, '2'])
def test_invalid_required_count_is_rejected(api, scoped, value):
    response = api.post('/api/tasks', json={
        'project_id': scoped['project_a'], 'task_name': 'Work', 'required_workers': value,
    }, headers=scoped['alpha'])
    assert response.status_code == 422
