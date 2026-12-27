"""Manager-scoped auto-assignment UX and stale-undo regression tests."""
from test_authorization_scopes import api, scoped
from app.ai_service import resolve_assignment_specialty
from app.models import Project, ProjectWorker, Task, TaskProgressLog, TaskWorker, Worker


def _worker(db, project_id, label):
    worker = Worker(name=label, email=f'{label}@example.test', project_id=project_id,
                    trade='skilled worker', specialties=['plumbing'])
    db.add(worker)
    db.flush()
    return worker


def _preview(api, scoped, project_id, needed=1, **context):
    return api.post('/api/ai/tasks/match-preview', params={
        'project_id': project_id, 'required_trade': 'skilled worker',
        'required_specialty': 'plumbing', 'required_workers': needed,
    }, json={'task_name': 'Plumber', **context}, headers=scoped['alpha'])


def test_roster_ranking_counts_other_project_work_without_double_counting(api, scoped, db):
    owner = db.get(Project, scoped['project_a']).manager_id
    second = Project(project_name='Second', location_address='B', manager_id=owner)
    db.add(second)
    db.flush()
    light = _worker(db, scoped['project_a'], 'light')
    busy = _worker(db, scoped['project_a'], 'busy')
    foreign = _worker(db, scoped['project_b'], 'foreign')
    work = Task(project_id=second.project_id, task_name='Open', status='in_progress',
                assigned_worker_id=busy.worker_id)
    done = Task(project_id=second.project_id, task_name='Done', status='approved',
                assigned_worker_id=light.worker_id)
    foreign_task = Task(project_id=scoped['project_b'], task_name='Foreign task', status='pending',
                        assigned_worker_id=light.worker_id)
    db.add_all([work, done, foreign_task])
    db.flush()
    db.add(TaskWorker(task_id=work.task_id, worker_id=busy.worker_id))
    db.commit()
    response = _preview(api, scoped, scoped['project_a'], needed=2)
    assert response.status_code == 200, response.text
    body = response.json()
    assert body['specialty_source'] == 'selected'
    rows = body['workers']
    by_worker = {r['worker_id']: r for r in rows}
    assert set(by_worker) == {light.worker_id, busy.worker_id, foreign.worker_id}
    assert rows[0]['worker_id'] == foreign.worker_id
    assert by_worker[foreign.worker_id]['active_task_count'] == 0
    assert by_worker[light.worker_id]['active_task_count'] == 1
    assert by_worker[busy.worker_id]['active_task_count'] == by_worker[busy.worker_id]['other_project_task_count'] == 1
    assert all(row['matched_specialty'] == 'plumbing' for row in rows)
    assert _preview(api, scoped, scoped['project_b']).status_code == 200
    assert _preview(api, scoped, scoped['project_a'], task_id=foreign_task.task_id).status_code == 404


def test_preview_and_existing_task_report_shortage_without_partial_assignment(api, scoped, db):
    _worker(db, scoped['project_a'], 'single')
    db.commit()
    preview = _preview(api, scoped, scoped['project_a'], needed=3)
    assert preview.status_code == 200
    assert (preview.json()['required_count'], preview.json()['eligible_count'],
            preview.json()['shortage']) == (3, 1, 2)
    task = Task(project_id=scoped['project_a'], task_name='Plumber', status='pending',
                trade='skilled worker', required_specialty='plumbing', required_workers=3)
    db.add(task)
    db.commit()
    response = api.post('/api/ai/tasks/auto-assign', headers=scoped['alpha'], json={
        'project_id': scoped['project_a'], 'task_ids': [task.task_id], 'dry_run': False,
    })
    assert response.status_code == 200, response.text
    item = response.json()['assignments'][0]
    assert item['skipped'] is True
    assert (item['required_count'], item['eligible_count']) == (3, 1)
    assert 'short by 2' in item['skip_reason']
    db.expire_all()
    assert db.get(Task, task.task_id).worker_ids == []


def _auto_assigned(api, scoped, db, status='pending', progress=None):
    worker = _worker(db, scoped['project_a'], 'undo-worker')
    task = Task(project_id=scoped['project_a'], task_name='Plumber', status=status, progress=progress,
                trade='skilled worker', required_specialty='plumbing', required_workers=1)
    db.add(task)
    db.commit()
    response = api.post('/api/ai/tasks/auto-assign', headers=scoped['alpha'], json={
        'project_id': scoped['project_a'], 'task_ids': [task.task_id], 'dry_run': False,
    })
    assert response.status_code == 200, response.text
    item = response.json()['assignments'][0]
    assert item['assigned_worker_ids'] == [worker.worker_id]
    if status == 'pending':
        db.expire_all()
        assert db.get(Task, task.task_id).status == 'in_progress'
        assert db.get(Task, task.task_id).progress == 0
        assert db.query(TaskProgressLog).filter_by(task_id=task.task_id, from_status='pending', to_status='in_progress').count() == 1
    return task.task_id, worker.worker_id, {
        'assignment_links': item['undo_assignment_links'],
        'worker_ids': item['undo_worker_ids'],
        'progress_log_id': item['undo_progress_log_id'],
        'status': item['undo_status'], 'progress': item['undo_progress'],
    }


def test_undo_checks_permissions_and_preserves_worker_and_membership(api, scoped, db):
    tid, wid, receipt = _auto_assigned(api, scoped, db)
    assert api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=receipt, headers=scoped['worker']).status_code == 403
    wrong = {**receipt, 'assignment_links': [999999]}
    assert api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=wrong, headers=scoped['alpha']).status_code == 409
    undone = api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=receipt, headers=scoped['beta'])
    assert undone.status_code == 200, undone.text
    db.expire_all()
    assert db.get(Task, tid).worker_ids == []
    assert db.get(Worker, wid) is not None
    assert db.get(Worker, wid).project_id == scoped['project_a']
    assert db.query(TaskProgressLog).filter_by(task_id=tid, action='assignment_undo').count() == 1
    assert api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=receipt, headers=scoped['alpha']).status_code == 409


def test_undo_does_not_erase_new_progress_or_photo_assignment(api, scoped, db):
    tid, wid, receipt = _auto_assigned(api, scoped, db)
    db.add(TaskProgressLog(task_id=tid, action='photo_assignment', note='new evidence'))
    db.commit()
    response = api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=receipt, headers=scoped['alpha'])
    assert response.status_code == 409
    db.expire_all()
    assert db.get(Task, tid).worker_ids == [wid]
    assert db.query(TaskProgressLog).filter_by(task_id=tid, action='photo_assignment').count() == 1


def test_undo_refuses_changed_primary_worker(api, scoped, db):
    tid, wid, receipt = _auto_assigned(api, scoped, db)
    db.get(Task, tid).assigned_worker_id = None
    db.commit()
    response = api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=receipt, headers=scoped['alpha'])
    assert response.status_code == 409
    db.expire_all()
    assert db.get(Task, tid).worker_ids == [wid]


def test_undo_preserves_existing_unchanged_in_progress_state(api, scoped, db):
    tid, _, receipt = _auto_assigned(api, scoped, db, status='in_progress', progress=40)
    response = api.post(f'/api/tasks/{tid}/auto-assignment/undo', json=receipt, headers=scoped['alpha'])
    assert response.status_code == 200, response.text
    db.expire_all()
    task = db.get(Task, tid)
    assert task.status == 'in_progress' and task.progress == 40 and task.worker_ids == []


def test_undo_keeps_cross_project_membership(api, scoped, db):
    owner = db.get(Project, scoped['project_a']).manager_id
    second = Project(project_name='Second', location_address='B', manager_id=owner)
    db.add(second)
    db.flush()
    worker = _worker(db, scoped['project_a'], 'multi-undo')
    task = Task(project_id=second.project_id, task_name='Plumber', status='pending',
                trade='skilled worker', required_specialty='plumbing', required_workers=1)
    db.add(task)
    db.commit()
    assigned = api.post('/api/ai/tasks/auto-assign', headers=scoped['alpha'], json={
        'project_id': second.project_id, 'task_ids': [task.task_id], 'dry_run': False,
    }).json()['assignments'][0]
    receipt = {'assignment_links': assigned['undo_assignment_links'],
               'worker_ids': assigned['undo_worker_ids'],
               'progress_log_id': assigned['undo_progress_log_id'],
               'status': assigned['undo_status'], 'progress': assigned['undo_progress']}
    assert api.post(f'/api/tasks/{task.task_id}/auto-assignment/undo', json=receipt,
                    headers=scoped['alpha']).status_code == 200
    db.expire_all()
    assert db.get(ProjectWorker, (second.project_id, worker.worker_id)) is not None
    assert db.get(Worker, worker.worker_id).project_id == scoped['project_a']


def test_batch_preview_balances_same_level_without_writing_assignments(api, scoped, db):
    first = _worker(db, scoped['project_a'], 'batch-first')
    second = _worker(db, scoped['project_a'], 'batch-second')
    tasks = [Task(project_id=scoped['project_a'], task_name='Plumber', status='pending',
                  trade='skilled worker', required_specialty='plumbing', required_workers=1)
             for _ in range(2)]
    db.add_all(tasks)
    db.commit()
    response = api.post('/api/ai/tasks/auto-assign', headers=scoped['alpha'], json={
        'project_id': scoped['project_a'], 'task_ids': [t.task_id for t in tasks], 'dry_run': True,
    })
    assert response.status_code == 200, response.text
    assignments = response.json()['assignments']
    assert {item['assigned_worker_id'] for item in assignments} == {first.worker_id, second.worker_id}
    db.expire_all()
    assert all(db.get(Task, t.task_id).worker_ids == [] for t in tasks)
    assert all(db.get(Task, t.task_id).status == 'pending' for t in tasks)


def test_keywords_recognise_plumbing_synonyms_and_avoid_tape_false_positive():
    for text in ['plumber', 'plumbers', 'pipe installation', 'repair water pipes', 'piping', 'pipework', 'pipefitter']:
        assert resolve_assignment_specialty(text, '', 'none', None) == ('plumbing', None)
    assert resolve_assignment_specialty('put tape on boxes', '', 'none', None) == (None, None)
    assert resolve_assignment_specialty('scaffolding inspection', '', 'none', None) == ('scaffolding', None)
    assert resolve_assignment_specialty('woodwork', '', 'none', None) == ('carpentry', None)
    assert resolve_assignment_specialty('bricklaying', '', 'none', None) == ('masonry', None)
    specialty, reason = resolve_assignment_specialty('plumber and electrician', '', 'none', None)
    assert specialty is None and 'multiple' in reason
    specialty, reason = resolve_assignment_specialty('install air conditioning', '', 'none', None)
    assert specialty is None and 'not in the Specialty list' in reason


def test_preview_explains_whether_specialty_came_from_task_text(api, scoped, db):
    _worker(db, scoped['project_a'], 'specialty-source')
    db.commit()
    response = api.post('/api/ai/tasks/match-preview', headers=scoped['alpha'], params={
        'project_id': scoped['project_a'], 'required_trade': 'any',
        'required_specialty': 'none', 'required_workers': 1,
    }, json={'task_name': 'Plumber'})
    assert response.status_code == 200, response.text
    assert response.json()['detected_specialty'] == 'plumbing'
    assert response.json()['specialty_source'] == 'task_text'
