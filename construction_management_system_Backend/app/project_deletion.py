"""Delete project records and durably queue their unshared stored objects."""
import logging
import os

from sqlalchemy import or_

from app import storage_service
from app.models import (
    AIDecisionLog, AttendanceLog, CommonTaskInstance, File, FileLink,
    InspectionWorker, Notification, PredictionHistory, Project,
    ProjectDeletionObject, Task, TaskProgressLog, TaskWorker, ToolboxIssue,
    Worker, WorkerNotification, ProjectWorker,
)

logger = logging.getLogger(__name__)
THUMBNAILS = "@local-thumbnails"
LOCAL_UPLOADS = "@local-uploads"


def _key(path, prefix=None):
    if not path:
        return None
    path = path.replace("\\", "/")
    if prefix and path.startswith(prefix + "/"):
        path = path[len(prefix) + 1:]
    # Absolute and traversal paths must never reach a deletion operation.
    if path.startswith("/"):
        raise ValueError("Unsafe stored object path")
    try:
        return storage_service.normalise_key(path)
    except storage_service.StorageError as exc:
        raise ValueError("Unsafe stored object path") from exc


def delete_project_records(db, project):
    """Delete rows atomically; queue object cleanup in the same transaction."""
    pid = project.project_id
    tasks = db.query(Task).filter(Task.project_id == pid).all()
    task_ids = [t.task_id for t in tasks]
    files = db.query(File).filter(File.project_id == pid).all()
    file_ids = [f.file_id for f in files]
    attendance = db.query(AttendanceLog).filter(AttendanceLog.project_id == pid).all()
    common = db.query(CommonTaskInstance).filter(CommonTaskInstance.project_id == pid).all()
    toolbox = db.query(ToolboxIssue).filter(ToolboxIssue.project_id == pid).all()
    common_evidence_file_ids = {
        file_id
        for (file_id,) in db.query(FileLink.file_id)
        .filter(
            FileLink.file_id.in_(file_ids),
            FileLink.entity_type == "common_task_instance",
        )
        .all()
    }
    photo_bucket = storage_service.bucket_name()
    file_bucket = os.getenv("SUPABASE_FILE_BUCKET", "buildsmart-files").strip() or "buildsmart-files"
    objects = set()

    def add(path, bucket, prefix=None):
        key = _key(path, prefix)
        if key:
            objects.add((bucket, key))

    for task in tasks:
        add(task.completion_photo_path, photo_bucket)
    for row in attendance:
        add(row.in_photo_path, photo_bucket)
        add(row.out_photo_path, photo_bucket)
    for row in common:
        add(row.photo_path, photo_bucket)
    for row in toolbox:
        add(row.take_photo_path, photo_bucket)
        add(row.return_photo_path, photo_bucket)
    for file in files:
        key = _key(file.file_path, "uploads")
        if key:
            # A Files row for a daily job only catalogues evidence in the
            # photo bucket.  Queue it there, not in the document bucket.
            objects.add((photo_bucket if file.file_id in common_evidence_file_ids else file_bucket, key))
            # Uploads are initially written here before being copied to Storage.
            if key.startswith("files/"):
                objects.add((LOCAL_UPLOADS, key[len("files/"):]))
        add(file.thumbnail_path, THUMBNAILS, "thumbnails")

    for bucket, key in objects:
        if not db.query(ProjectDeletionObject.id).filter_by(bucket=bucket, object_key=key).first():
            db.add(ProjectDeletionObject(bucket=bucket, object_key=key))

    if task_ids:
        db.query(TaskWorker).filter(TaskWorker.task_id.in_(task_ids)).delete(synchronize_session=False)
        db.query(TaskProgressLog).filter(TaskProgressLog.task_id.in_(task_ids)).delete(synchronize_session=False)
    for model in (Notification, WorkerNotification):
        condition = (model.related_entity_type == "project") & (model.related_entity_id == pid)
        if task_ids:
            condition = or_(condition, (model.related_entity_type == "task") & model.related_entity_id.in_(task_ids))
        db.query(model).filter(condition).delete(synchronize_session=False)
    link_condition = FileLink.file_id.in_(file_ids)
    if task_ids:
        link_condition = or_(link_condition, (FileLink.entity_type == "task") & FileLink.entity_id.in_(task_ids))
    link_condition = or_(link_condition, (FileLink.entity_type == "project") & (FileLink.entity_id == pid))
    db.query(FileLink).filter(link_condition).delete(synchronize_session=False)
    ai_condition = AIDecisionLog.project_id == pid
    if task_ids:
        ai_condition = or_(ai_condition, AIDecisionLog.task_id.in_(task_ids))
    db.query(AIDecisionLog).filter(ai_condition).delete(synchronize_session=False)
    for model in (AttendanceLog, CommonTaskInstance, InspectionWorker, ToolboxIssue, PredictionHistory, File, Task):
        db.query(model).filter(model.project_id == pid).delete(synchronize_session=False)
    for worker in db.query(Worker).filter(Worker.project_id == pid).all():
        if worker.owner_manager_id is None:
            worker.owner_manager_id = project.manager_id
        other = (db.query(ProjectWorker.project_id).filter(
            ProjectWorker.worker_id == worker.worker_id, ProjectWorker.project_id != pid
        ).order_by(ProjectWorker.project_id).first())
        worker.project_id = other[0] if other else None
    db.flush()
    db.query(ProjectWorker).filter(ProjectWorker.project_id == pid).delete(synchronize_session=False)
    # Use a bulk delete: ORM relationship cascades must not null other records.
    db.query(Project).filter(Project.project_id == pid).delete(synchronize_session=False)
    db.commit()
    return len(objects)


def _is_referenced(db, bucket, key):
    """Keep objects still referenced by another project, including shared photos."""
    aliases = {key, "uploads/" + key}
    if bucket == LOCAL_UPLOADS:
        aliases.update({"files/" + key, "uploads/files/" + key})
    if bucket == THUMBNAILS:
        aliases.add("thumbnails/" + key)
        columns = (File.thumbnail_path,)
    else:
        # Check all object-bearing columns even if buckets are configured to
        # coincide; over-preservation is safer than deleting a shared object.
        columns = (File.file_path, Task.completion_photo_path, AttendanceLog.in_photo_path,
                   AttendanceLog.out_photo_path, CommonTaskInstance.photo_path,
                   ToolboxIssue.take_photo_path, ToolboxIssue.return_photo_path)
    aliases.update(value.replace("/", "\\") for value in list(aliases))
    return any(db.query(column).filter(column.in_(aliases)).first() is not None for column in columns)


def _remove_object(bucket, key):
    """Remove only inside known roots; raise on failure so the queue survives."""
    key = _key(key)
    if bucket in (THUMBNAILS, LOCAL_UPLOADS):
        root = os.path.abspath("thumbnails" if bucket == THUMBNAILS else storage_service.UPLOAD_DIR)
        path = os.path.abspath(os.path.join(root, *key.split("/")))
        if os.path.commonpath((root, path)) != root:
            raise ValueError("Unsafe object path")
    else:
        path = storage_service.local_abs_path(key)
        root = os.path.abspath(storage_service.UPLOAD_DIR)
    if os.path.commonpath((os.path.realpath(root), os.path.realpath(path))) != os.path.realpath(root):
        raise ValueError("Unsafe object path")
    try:
        os.remove(path)
    except FileNotFoundError:
        pass
    if bucket not in (THUMBNAILS, LOCAL_UPLOADS):
        if storage_service.remote_enabled():
            status, _ = storage_service._http("DELETE", storage_service._object_url(key, bucket=bucket),
                headers=storage_service._auth_headers(), timeout=storage_service._SIGN_TIMEOUT)
            if not (200 <= status < 300 or status == 404):
                raise storage_service.StorageError("Storage delete failed")
        elif os.getenv("STORAGE_BACKEND", "").lower() != "local":
            raise storage_service.StorageError("Storage is not configured")


def process_project_deletion_objects(db, limit=100):
    """Retry queued removals; failed rows remain for a future sweep."""
    rows = db.query(ProjectDeletionObject).order_by(ProjectDeletionObject.attempts, ProjectDeletionObject.id).limit(limit).all()
    for row in rows:
        row_id = row.id
        try:
            if not _is_referenced(db, row.bucket, row.object_key):
                _remove_object(row.bucket, row.object_key)
            db.delete(row)
            db.commit()
        except Exception as exc:
            db.rollback()
            db.query(ProjectDeletionObject).filter_by(id=row_id).update({
                ProjectDeletionObject.attempts: ProjectDeletionObject.attempts + 1,
            }, synchronize_session=False)
            db.commit()
            logger.warning("Project object cleanup failed (%s); it will be retried", type(exc).__name__)
