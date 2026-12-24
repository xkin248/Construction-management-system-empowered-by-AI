from sqlalchemy import create_engine, text
from app.db_migrate import ensure_required_workers_column


def test_additive_worker_count_migration_is_idempotent():
    engine = create_engine('sqlite://')
    with engine.begin() as conn:
        conn.execute(text('CREATE TABLE tasks (task_id INTEGER PRIMARY KEY, task_name TEXT NOT NULL)'))
        conn.execute(text("INSERT INTO tasks (task_id, task_name) VALUES (1, 'Original task')"))
    assert ensure_required_workers_column(engine) == ['tasks.required_workers']
    assert ensure_required_workers_column(engine) == []
    with engine.connect() as conn:
        row = conn.execute(text('SELECT task_name, required_workers FROM tasks WHERE task_id = 1')).one()
    assert row.task_name == 'Original task'
    assert row.required_workers is None
    engine.dispose()
