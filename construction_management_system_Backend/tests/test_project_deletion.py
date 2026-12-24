"""Project deletion uses only disposable SQLite data and local test objects."""
from datetime import date, datetime

from sqlalchemy import text
from test_authorization_scopes import api, scoped  # shared isolated API fixtures
from app import project_deletion, storage_service
from app.models import (
    AIDecisionLog, AttendanceLog, CommonTaskInstance, File, FileLink,
    InspectionWorker, Notification, PredictionHistory, Project,
    ProjectDeletionObject, Task, TaskProgressLog, TaskWorker, ToolboxIssue,
    Worker, WorkerNotification,
)


def test_deletion_removes_project_records_without_deleting_other_projects(api, scoped, db):
    db.execute(text('PRAGMA foreign_keys=ON'))
    pid = scoped['project_a']
    tid = scoped['own_task']
    wid = scoped['worker_id']
    other = scoped['project_b']
    manager_id = db.get(Project, pid).manager_id
    file = File(original_name='plan.pdf', stored_name='plan.pdf', file_path='files/plan.pdf',
                file_size=1, mime_type='application/pdf', uploaded_by=manager_id, project_id=pid)
    db.add(file)
    db.flush()
    db.add_all([
        TaskWorker(task_id=tid, worker_id=wid),
        TaskProgressLog(task_id=tid, to_status='pending'),
        AttendanceLog(project_id=pid, worker_id=wid, in_photo_path='attendance/a.jpg'),
        CommonTaskInstance(project_id=pid, task_kind='briefing', work_date=date(2026, 1, 1), photo_path='common/a.jpg'),
        InspectionWorker(project_id=pid, worker_id=wid),
        ToolboxIssue(project_id=pid, worker_id=wid, tool_name='drill', taken_at=datetime(2026, 1, 1), take_photo_path='toolbox/a.jpg'),
        PredictionHistory(project_id=pid), AIDecisionLog(project_id=pid, task_id=tid),
        FileLink(file_id=file.file_id, entity_type='task', entity_id=tid),
        Notification(manager_id=manager_id, notification_type='task', title='t', content='x', related_entity_type='task', related_entity_id=tid),
        WorkerNotification(worker_id=wid, title='t', content='x', related_entity_type='task', related_entity_id=tid),
        Task(project_id=other, task_name='keep'),
    ])
    db.commit()
    assert api.delete(f'/api/projects/{pid}', headers=scoped['alpha']).status_code == 200
    db.expire_all()
    assert db.get(Project, pid) is None
    assert db.get(Project, other) is not None
    assert db.get(Worker, wid).project_id is None
    assert db.query(Task).filter_by(project_id=other).count() == 1
    for model in (TaskWorker, TaskProgressLog, AttendanceLog, CommonTaskInstance, InspectionWorker,
                  ToolboxIssue, PredictionHistory, AIDecisionLog, File, FileLink, Notification, WorkerNotification):
        assert db.query(model).count() == 0, model
    assert {x.object_key for x in db.query(ProjectDeletionObject)} >= {
        'attendance/a.jpg', 'common/a.jpg', 'toolbox/a.jpg', 'files/plan.pdf'}


def test_cleanup_retains_shared_file_and_retries_failures(db, monkeypatch, tmp_path):
    monkeypatch.setenv('STORAGE_BACKEND', 'local')
    monkeypatch.setattr(storage_service, 'UPLOAD_DIR', str(tmp_path))
    monkeypatch.setattr(project_deletion.storage_service, 'UPLOAD_DIR', str(tmp_path))
    (tmp_path / 'attendance').mkdir()
    (tmp_path / 'attendance' / 'shared.jpg').write_bytes(b'shared')
    (tmp_path / 'attendance' / 'failed.jpg').write_bytes(b'failed')
    project = Project(project_name='keep', location_address='x')
    db.add(project)
    db.flush()
    db.add(AttendanceLog(project_id=project.project_id, in_photo_path='attendance/shared.jpg'))
    db.add_all([
        ProjectDeletionObject(bucket=storage_service.bucket_name(), object_key='attendance/shared.jpg'),
        ProjectDeletionObject(bucket=storage_service.bucket_name(), object_key='attendance/failed.jpg'),
    ])
    db.commit()
    real_remove = project_deletion._remove_object
    def fail_one(bucket, key):
        if key.endswith('failed.jpg'):
            raise OSError('temporary storage failure')
        real_remove(bucket, key)
    monkeypatch.setattr(project_deletion, '_remove_object', fail_one)
    project_deletion.process_project_deletion_objects(db)
    assert (tmp_path / 'attendance' / 'shared.jpg').exists()
    assert db.query(ProjectDeletionObject).count() == 1
    monkeypatch.setattr(project_deletion, '_remove_object', real_remove)
    project_deletion.process_project_deletion_objects(db)
    assert not (tmp_path / 'attendance' / 'failed.jpg').exists()
    assert db.query(ProjectDeletionObject).count() == 0


def test_failed_remote_delete_remains_queued(db, monkeypatch, tmp_path):
    monkeypatch.setattr(storage_service, 'UPLOAD_DIR', str(tmp_path))
    monkeypatch.setattr(storage_service, 'remote_enabled', lambda: True)
    monkeypatch.setattr(storage_service, '_http', lambda *args, **kwargs: (503, b''))
    db.add(ProjectDeletionObject(bucket='photos', object_key='attendance/remote.jpg'))
    db.commit()
    project_deletion.process_project_deletion_objects(db)
    queued = db.query(ProjectDeletionObject).one()
    assert queued.attempts == 1


def test_unsafe_path_aborts_entire_deletion(api, scoped, db):
    pid = scoped['project_b']
    db.add(AttendanceLog(project_id=pid, in_photo_path='../outside.jpg'))
    db.commit()
    assert api.delete(f'/api/projects/{pid}', headers=scoped['beta']).status_code == 409
    db.expire_all()
    assert db.get(Project, pid) is not None
    assert db.query(AttendanceLog).filter_by(project_id=pid).count() == 1
    assert db.query(ProjectDeletionObject).count() == 0
