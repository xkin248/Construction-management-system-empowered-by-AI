from sqlalchemy import create_engine, text
from app.db_migrate import ensure_project_worker_membership


def test_legacy_memberships_are_backfilled_and_migration_is_idempotent():
    engine = create_engine('sqlite://')
    with engine.begin() as conn:
        conn.execute(text('CREATE TABLE managers (manager_id INTEGER PRIMARY KEY)'))
        conn.execute(text('CREATE TABLE projects (project_id INTEGER PRIMARY KEY, manager_id INTEGER)'))
        conn.execute(text('CREATE TABLE workers (worker_id INTEGER PRIMARY KEY, project_id INTEGER)'))
        conn.execute(text('INSERT INTO managers (manager_id) VALUES (4)'))
        conn.execute(text('INSERT INTO projects (project_id, manager_id) VALUES (7, 4)'))
        conn.execute(text('INSERT INTO workers (worker_id, project_id) VALUES (9, 7)'))
    ensure_project_worker_membership(engine)
    ensure_project_worker_membership(engine)
    with engine.connect() as conn:
        assert conn.execute(text('SELECT owner_manager_id FROM workers WHERE worker_id=9')).scalar_one() == 4
        assert conn.execute(text('SELECT COUNT(*) FROM project_workers WHERE project_id=7 AND worker_id=9')).scalar_one() == 1
