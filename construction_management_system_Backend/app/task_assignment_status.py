"""Task lifecycle transition performed after a manager assigns workers."""
from datetime import datetime

from app.models import TaskProgressLog


def start_assigned_pending_task(db, task, worker_ids, *, actor_id=None, actor_name=None):
    """Start a pending task only after a nonempty assignment has succeeded."""
    if not worker_ids or (task.status or "pending").lower() != "pending":
        return False
    task.status = "in_progress"
    if task.progress is None:
        task.progress = 0
    if task.started_at is None:
        task.started_at = datetime.utcnow()
    db.add(TaskProgressLog(
        task_id=task.task_id,
        from_status="pending",
        to_status="in_progress",
        action="status",
        note="Task started when workers were assigned",
        changed_by_id=actor_id,
        changed_by_name=actor_name,
    ))
    return True
