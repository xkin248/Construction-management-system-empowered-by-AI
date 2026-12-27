"""Worker task evidence requires an active check-in at the task project."""
from datetime import date, datetime, timedelta

import pytest

from app.models import AttendanceLog, CommonTaskInstance, File, Manager, Project, Task, TaskProgressLog, Worker
from app.routers.auth import mk_tok
from app.routers.common_task import router as common_task_router


@pytest.fixture
def task_context(client, db, monkeypatch):
    import app.routers.ai_task as tasks
    import app.routers.common_task as common

    client.app.include_router(common_task_router, prefix='/api')
    manager = Manager(full_name='Manager', email='gate-manager@example.com', password_hash='x', role='site_manager')
    db.add(manager)
    db.flush()
    project = Project(project_name='Site A', location_address='A', manager_id=manager.manager_id)
    other = Project(project_name='Site B', location_address='B', manager_id=manager.manager_id)
    db.add_all([project, other])
    db.flush()
    worker = Worker(name='Worker', email='gate-worker@example.com', password_hash='x', role='worker', project_id=project.project_id)
    colleague = Worker(name='Colleague', email='gate-other@example.com', password_hash='x', role='worker', project_id=project.project_id)
    db.add_all([worker, colleague])
    db.flush()
    task = Task(task_name='Install', project_id=project.project_id, assigned_worker_id=worker.worker_id, status='in_progress', progress=10)
    daily = CommonTaskInstance(project_id=project.project_id, task_kind='housekeeping', work_date=date.today(), status='pending')
    db.add_all([task, daily])
    db.commit()
    stored = []
    def task_photo(*args, **kwargs):
        stored.append('task')
        return 'task_completion/test.jpg'
    def common_photo(*args, **kwargs):
        stored.append('common')
        return 'common_task/test.jpg'
    monkeypatch.setattr(tasks, 'save_task_photo', task_photo)
    monkeypatch.setattr(common, 'save_common_task_photo', common_photo)
    monkeypatch.setattr(tasks, 'delete_task_photo', lambda *_: None)
    return {
        'worker': worker.worker_id, 'colleague': colleague.worker_id,
        'project': project.project_id, 'other_project': other.project_id,
        'task': task.task_id, 'daily': daily.instance_id,
        'headers': {'Authorization': f"Bearer {mk_tok(worker.email, 'worker')}"},
        'manager': {'Authorization': f"Bearer {mk_tok(manager.email, 'manager')}"},
        'stored': stored,
    }


def uploads(client, ctx):
    headers = ctx['headers']
    return [
        client.put(f"/api/tasks/{ctx['task']}", headers=headers, json={'progress': 50, 'progress_photo_base64': '/9j/'}),
        client.post(f"/api/tasks/{ctx['task']}/complete", headers=headers, json={'photo_base64': '/9j/'}),
        client.post(f"/api/common-tasks/{ctx['daily']}/complete", headers=headers, json={'photo_base64': '/9j/'}),
    ]


@pytest.mark.parametrize('case', ['missing', 'other_project', 'other_worker', 'checked_out', 'rejected', 'yesterday'])
def test_uploads_are_rejected_without_current_project_checkin(client, db, task_context, case):
    ctx = task_context
    if case != 'missing':
        db.add(AttendanceLog(
            worker_id=ctx['colleague'] if case == 'other_worker' else ctx['worker'],
            project_id=ctx['other_project'] if case == 'other_project' else ctx['project'],
            status=case if case in ('checked_out', 'rejected') else 'checked_in',
            check_in_time=datetime.utcnow() - timedelta(days=1) if case == 'yesterday' else datetime.utcnow(),
            check_out_time=datetime.utcnow() if case == 'checked_out' else None,
        ))
        db.commit()
    for response in uploads(client, ctx):
        assert response.status_code == 403, response.text
        assert 'Check in to this project' in response.json()['detail']
    db.expire_all()
    assert ctx['stored'] == []
    assert db.get(Task, ctx['task']).progress == 10
    assert db.get(Task, ctx['task']).status == 'in_progress'
    assert db.get(CommonTaskInstance, ctx['daily']).status == 'pending'
    assert db.query(File).count() == 0
    assert db.query(TaskProgressLog).count() == 0


def test_active_checkin_allows_uploads_until_checkout(client, db, task_context):
    ctx = task_context
    attendance = AttendanceLog(worker_id=ctx['worker'], project_id=ctx['project'], status='checked_in', check_in_time=datetime.utcnow())
    db.add(attendance)
    db.commit()
    for response in uploads(client, ctx):
        assert response.status_code == 200, response.text
    db.expire_all()
    assert db.get(Task, ctx['task']).status == 'submitted'
    assert db.get(CommonTaskInstance, ctx['daily']).status == 'done'
    attendance = db.get(AttendanceLog, attendance.attendance_id)
    attendance.status = 'checked_out'
    attendance.check_out_time = datetime.utcnow()
    db.commit()
    response = client.post(f"/api/common-tasks/{ctx['daily']}/complete", headers=ctx['headers'], json={'photo_base64': '/9j/'})
    assert response.status_code == 403
    assert ctx['stored'] == ['task', 'task', 'common']


def test_manager_updates_do_not_require_worker_checkin(client, task_context):
    ctx = task_context
    response = client.put(f"/api/tasks/{ctx['task']}", headers=ctx['manager'], json={'progress': 50})
    assert response.status_code == 200, response.text

def test_take_and_return_are_independent_photo_tasks(client, db, task_context):
    ctx = task_context
    response = client.get('/api/common-tasks/today', headers=ctx['headers'], params={'project_id': ctx['project']})
    assert response.status_code == 200, response.text
    rows = {row['task_kind']: row for row in response.json()['tasks']}
    take, returned = rows['toolbox'], rows['toolbox_return']
    assert take['instance_id'] != returned['instance_id']
    db.add(AttendanceLog(worker_id=ctx['worker'], project_id=ctx['project'], status='checked_in', check_in_time=datetime.utcnow()))
    db.commit()
    path = f"/api/common-tasks/{take['instance_id']}/complete"
    assert client.post(path, headers=ctx['headers'], json={}).status_code == 422
    assert client.post(path, headers=ctx['headers'], json={'photo_base64': '/9j/'}).status_code == 200
    db.expire_all()
    assert db.get(CommonTaskInstance, returned['instance_id']).status == 'pending'
    assert client.post(f"/api/common-tasks/{returned['instance_id']}/complete", headers=ctx['headers'], json={'photo_base64': '/9j/'}).status_code == 200
    db.expire_all()
    assert db.get(CommonTaskInstance, take['instance_id']).status == 'done'
    assert db.get(CommonTaskInstance, returned['instance_id']).status == 'done'
    assert ctx['stored'] == ['common', 'common']
