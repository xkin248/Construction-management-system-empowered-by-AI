"""Project membership is explicit, manager-scoped and preserves worker accounts."""
from test_authorization_scopes import api, scoped
from app.models import AttendanceLog, Project, ProjectWorker, Task, Worker


def _second_site(db, scoped):
    owner = db.get(Project, scoped['project_a']).manager_id
    site = Project(project_name='Second site', location_address='B', manager_id=owner)
    db.add(site)
    db.commit()
    return site.project_id


def test_add_worker_to_two_projects_and_auto_assign(api, scoped, db):
    pid = _second_site(db, scoped)
    worker = db.get(Worker, scoped['worker_id'])
    worker.trade = 'skilled worker'
    worker.specialties = ['plumbing']
    db.commit()
    url = f"/api/projects/{pid}/workers/{worker.worker_id}"
    assert api.post(url, headers=scoped['alpha']).status_code == 200
    assert api.post(url, headers=scoped['alpha']).status_code == 200
    db.expire_all()
    assert db.get(Worker, worker.worker_id).project_id == scoped['project_a']
    assert db.get(ProjectWorker, (pid, worker.worker_id)) is not None
    project_list = api.get('/api/projects', headers=scoped['worker']).json()
    assert {p['project_id'] for p in project_list} == {pid, scoped['project_a']}
    match = api.post('/api/ai/tasks/match', params={
        'project_id': pid, 'required_trade': 'skilled worker', 'auto_select': 'true',
        'required_specialty': 'plumbing',
    }, json={'task_name': 'Install plumbing'}, headers=scoped['alpha'])
    assert match.status_code == 200, match.text
    assert [w['worker_id'] for w in match.json()] == [worker.worker_id]
    created = api.post('/api/tasks', json={
        'project_id': pid, 'task_name': 'Install plumbing', 'trade': 'skilled worker',
        'required_specialty': 'plumbing', 'required_workers': 1,
    }, headers=scoped['alpha'])
    assert created.status_code == 200, created.text
    task_id = created.json()['task_id']
    assigned = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': pid, 'task_ids': [task_id], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert assigned.status_code == 200, assigned.text
    assert assigned.json()['assignments'][0]['assigned_worker_ids'] == [worker.worker_id]
    assert api.get(f'/api/tasks/{task_id}', headers=scoped['worker']).status_code == 200
    assert api.delete(url, headers=scoped['alpha']).status_code == 409


def test_four_attendance_plumbers_are_assigned_without_prejoining_project(api, scoped, db):
    pid = _second_site(db, scoped)
    workers = [Worker(name=f'Plumber {n}', email=f'plumber{n}@example.test',
                      trade='skilled worker', specialties=['plumbing'],
                      project_id=scoped['project_a']) for n in range(5)]
    db.add_all(workers)
    db.commit()
    ids = [w.worker_id for w in workers]
    preview = api.post('/api/ai/tasks/match', params={
        'project_id': pid, 'required_trade': 'skilled worker', 'auto_select': 'true',
        'required_specialty': 'plumbing',
    }, json={'task_name': 'Install plumbing'}, headers=scoped['alpha'])
    assert preview.status_code == 200, preview.text
    assert set(ids).issubset({w['worker_id'] for w in preview.json()})
    assert all(db.get(ProjectWorker, (pid, wid)) is None for wid in ids)
    created = api.post('/api/tasks', json={
        'project_id': pid, 'task_name': 'plumber', 'trade': 'skilled worker',
        'required_specialty': 'plumbing', 'required_workers': 4,
    }, headers=scoped['alpha'])
    assert created.status_code == 200, created.text
    task_id = created.json()['task_id']
    preview_assignment = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': pid, 'task_ids': [task_id], 'dry_run': True,
    }, headers=scoped['alpha'])
    assert preview_assignment.status_code == 200
    assert len(preview_assignment.json()['assignments'][0]['assigned_worker_ids']) == 4
    db.expire_all()
    assert all(db.get(ProjectWorker, (pid, wid)) is None for wid in ids)
    result = api.post('/api/ai/tasks/auto-assign', json={
        'project_id': pid, 'task_ids': [task_id], 'dry_run': False,
    }, headers=scoped['alpha'])
    assert result.status_code == 200, result.text
    chosen = result.json()['assignments'][0]['assigned_worker_ids']
    assert len(chosen) == 4 and set(chosen).issubset(ids)
    db.expire_all()
    assert all(db.get(Worker, wid).project_id == scoped['project_a'] for wid in ids)
    assert all(db.get(ProjectWorker, (pid, wid)) is not None for wid in chosen)


def test_form_auto_assign_joins_selected_roster_worker_but_not_foreign_worker(api, scoped, db):
    pid = _second_site(db, scoped)
    worker = db.get(Worker, scoped['worker_id'])
    worker.trade = 'skilled worker'
    worker.specialties = ['plumbing']
    foreign = Worker(name='Foreign plumber', email='foreign-plumber@example.test',
                     trade='skilled worker', specialties=['plumbing'], project_id=scoped['project_b'])
    db.add(foreign)
    db.commit()
    payload = {'project_id': pid, 'task_name': 'Install plumbing', 'trade': 'skilled worker',
               'required_specialty': 'plumbing', 'required_workers': 1, 'auto_assignment': True}
    match = api.post('/api/ai/tasks/match', params={
        'project_id': pid, 'required_trade': 'skilled worker', 'auto_select': 'true',
        'required_specialty': 'plumbing',
    }, json={'task_name': 'Install plumbing'}, headers=scoped['alpha'])
    assert match.status_code == 200
    assert worker.worker_id in [row['worker_id'] for row in match.json()]
    assert foreign.worker_id not in [row['worker_id'] for row in match.json()]
    denied = api.post('/api/tasks', json={**payload, 'worker_ids': [foreign.worker_id]}, headers=scoped['alpha'])
    assert denied.status_code == 409
    assert db.get(ProjectWorker, (pid, foreign.worker_id)) is None
    created = api.post('/api/tasks', json={**payload, 'worker_ids': [worker.worker_id]}, headers=scoped['alpha'])
    assert created.status_code == 200, created.text
    db.expire_all()
    assert db.get(ProjectWorker, (pid, worker.worker_id)) is not None
    assert db.get(Worker, worker.worker_id).project_id == scoped['project_a']


def test_remove_membership_keeps_account_other_projects_and_owner(api, scoped, db):
    pid = _second_site(db, scoped)
    wid = scoped['worker_id']
    assert api.post(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    # Original project contains an open task, so only the second project can be removed.
    assert api.delete(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    db.expire_all()
    assert db.get(Worker, wid).project_id == scoped['project_a']
    assert db.get(ProjectWorker, (pid, wid)) is None
    assert api.get(f'/api/projects/{pid}', headers=scoped['worker']).status_code == 403
    assert api.post(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    assert api.delete(f"/api/projects/{scoped['project_a']}/workers/{wid}", headers=scoped['alpha']).status_code == 409


def test_task_cannot_move_with_nonmember_crew(api, scoped, db):
    pid = _second_site(db, scoped)
    task_id = scoped['own_task']
    move = api.put(f'/api/tasks/{task_id}', json={'project_id': pid}, headers=scoped['alpha'])
    assert move.status_code == 409
    db.expire_all()
    assert db.get(Task, task_id).project_id == scoped['project_a']
    assert api.post(f"/api/projects/{pid}/workers/{scoped['worker_id']}", headers=scoped['alpha']).status_code == 200
    move = api.put(f'/api/tasks/{task_id}', json={'project_id': pid}, headers=scoped['alpha'])
    assert move.status_code == 200, move.text


def test_cannot_add_other_managers_workers_or_access_other_project(api, scoped, db):
    pid = _second_site(db, scoped)
    foreign = Worker(name='Other worker', email='other@example.test', trade='skilled worker', project_id=scoped['project_b'])
    db.add(foreign)
    db.commit()
    assert api.post(f'/api/projects/{pid}/workers/{foreign.worker_id}', headers=scoped['alpha']).status_code == 403
    assert api.post(f"/api/projects/{scoped['project_b']}/workers/{scoped['worker_id']}", headers=scoped['alpha']).status_code == 403
    assert api.post(f'/api/projects/{pid}/workers/{scoped["worker_id"]}', headers=scoped['worker']).status_code == 403


def test_removing_last_project_keeps_worker_in_manager_roster(api, scoped, db):
    wid = scoped['worker_id']
    own_task = db.get(Task, scoped['own_task'])
    own_task.status = 'completed'
    db.commit()
    assert api.delete(f"/api/projects/{scoped['project_a']}/workers/{wid}", headers=scoped['alpha']).status_code == 200
    db.expire_all()
    worker = db.get(Worker, wid)
    assert worker is not None and worker.project_id is None
    assert worker.owner_manager_id == db.get(Project, scoped['project_a']).manager_id
    assert wid in [w['worker_id'] for w in api.get('/api/workers', headers=scoped['alpha']).json()]
    assert api.get(f"/api/tasks/{scoped['own_task']}", headers=scoped['worker']).status_code == 403
    assert api.get(f"/api/tasks/{scoped['own_task']}", headers=scoped['alpha']).status_code == 200
    board = api.get('/api/worker/task-board', headers=scoped['worker'])
    assert board.status_code == 200 and not board.json()['tasks']
    assert api.post(f"/api/projects/{scoped['project_a']}/workers/{wid}", headers=scoped['alpha']).status_code == 200


def test_delete_primary_project_preserves_other_membership(api, scoped, db):
    pid = _second_site(db, scoped)
    wid = scoped['worker_id']
    assert api.post(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    assert api.delete(f"/api/projects/{scoped['project_a']}", headers=scoped['alpha']).status_code == 200
    db.expire_all()
    assert db.get(Worker, wid).project_id == pid
    assert db.get(ProjectWorker, (pid, wid)) is not None
    assert api.get(f'/api/projects/{pid}', headers=scoped['worker']).status_code == 200


def test_secondary_project_common_tasks_and_checkin_authorization(api, scoped, db):
    from app.routers.attendance import router as attendance_router
    api.app.include_router(attendance_router, prefix='/api')
    pid = _second_site(db, scoped)
    wid = scoped['worker_id']
    assert api.post(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    checklist = api.get(f'/api/common-tasks/today?project_id={pid}', headers=scoped['worker'])
    assert checklist.status_code == 200, checklist.text
    assert checklist.json()['project_id'] == pid
    checkin = api.post('/api/attendance/worker/check-in', headers=scoped['worker'],
                       json={'project_id': pid, 'lat': 0, 'lng': 0})
    # Membership passes; the existing mandatory live-photo protection remains.
    assert checkin.status_code == 422 and 'photo' in checkin.json()['detail'].lower()
    denied = api.post('/api/attendance/worker/check-in', headers=scoped['worker'],
                      json={'project_id': scoped['project_b'], 'lat': 0, 'lng': 0})
    assert denied.status_code == 400 and 'not assigned' in denied.json()['detail'].lower()
    assert api.delete(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    assert api.get(f'/api/common-tasks/today?project_id={pid}', headers=scoped['worker']).status_code == 403


def test_project_attendance_does_not_show_another_project_checkin(api, scoped, db):
    from app.routers.attendance import router as attendance_router
    api.app.include_router(attendance_router, prefix='/api')
    pid = _second_site(db, scoped)
    wid = scoped['worker_id']
    assert api.post(f'/api/projects/{pid}/workers/{wid}', headers=scoped['alpha']).status_code == 200
    db.add(AttendanceLog(project_id=scoped['project_a'], worker_id=wid, status='checked_in'))
    db.commit()
    primary = api.get(f"/api/attendance/today?project_id={scoped['project_a']}", headers=scoped['alpha'])
    secondary = api.get(f'/api/attendance/today?project_id={pid}', headers=scoped['alpha'])
    assert primary.status_code == secondary.status_code == 200
    assert primary.json()['present'] + primary.json()['late'] == 1
    assert secondary.json()['present'] == 0 and secondary.json()['late'] == 0
