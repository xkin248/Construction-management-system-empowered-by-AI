"""Lightweight schema migrations for existing databases (no Alembic).

BuildSmart relies on ``Base.metadata.create_all`` at startup, which creates
missing *tables* but never alters existing ones. This module adds missing
*columns* to already-existing tables so an old SQLite database keeps working
after new model fields are introduced.

Usage: call ``ensure_settings_columns(engine)`` right after ``create_all``.
"""
from sqlalchemy import inspect, text

from app import models  # noqa: F401  (registers every table on Base.metadata)

# New columns added to the settings table over time: {column: server_default}
_SETTINGS_ADDITIONS = {}

# Work-hour corrections applied to existing settings rows on startup.
# Old defaults were 08:00-10:30 / 15:00-17:00; work hours are now 08:00-17:00
# with a lunch break 12:00-13:00.
_SETTINGS_CORRECTIONS = {
    "work_start": ("07:00 AM", "08:00 AM"),
    "late_threshold": ("07:30 AM", "08:30 AM"),
}

# FCM push tokens added to existing user tables over time:
# {table: {column: column_ddl}}
_FCM_COLUMN_ADDITIONS = {
    "workers": {
        "fcm_token": "VARCHAR(500)",
    },
    "managers": {
        "fcm_token": "VARCHAR(500)",
    },
}

# Manager attendance columns added to attendance_logs over time.
_ATTENDANCE_COLUMN_ADDITIONS = {
    "attendance_logs": {
        "manager_id": "INTEGER",
        "in_verified": "BOOLEAN NOT NULL DEFAULT 0",
        "out_verified": "BOOLEAN",
    },
}

# Task lifecycle timestamp columns added to the tasks table over time.
# SQLite accepts DATETIME (affinity); PostgreSQL needs TIMESTAMP WITH TIME ZONE
# to match models.Column(DateTime(timezone=True)).
_TASK_TIMESTAMP_COLUMNS = {
    "started_at": "DATETIME",
    "completed_at": "DATETIME",
}

_POSTGRES_TASK_TIMESTAMP_DDL = {
    "started_at": "TIMESTAMP WITH TIME ZONE",
    "completed_at": "TIMESTAMP WITH TIME ZONE",
}


def ensure_settings_columns(engine) -> list:
    """Keep the startup hook non-destructive after retiring time settings.

    Works on any SQLAlchemy engine; only touches the ``settings`` table and
    Historical columns are deliberately left untouched and no new attendance
    configuration columns are created. Returns the list of added columns.
    """
    added = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    if "settings" not in tables:
        return added

    existing = {c["name"] for c in inspector.get_columns("settings")}
    missing = {k: v for k, v in _SETTINGS_ADDITIONS.items() if k not in existing}
    if not missing:
        return added

    with engine.begin() as conn:
        for col, default in missing.items():
            # SQLite does NOT support parameter binding in ALTER TABLE ADD COLUMN
            # DEFAULT ? — the default must be inlined. Values are controlled
            # constants from _SETTINGS_ADDITIONS (safe against injection).
            conn.execute(
                text(
                    "ALTER TABLE settings ADD COLUMN %s VARCHAR(20) "
                    "NOT NULL DEFAULT '%s'" % (col, default)
                )
            )
            added.append(col)

    # Bring existing rows in line with the new 08:00-17:00 work hours.
    with engine.begin() as conn:
        for col, (old_val, new_val) in _SETTINGS_CORRECTIONS.items():
            conn.execute(
                text(
                    "UPDATE settings SET %s = '%s' WHERE %s = '%s'"
                    % (col, new_val, col, old_val)
                )
            )
    return added


def ensure_project_attendance_defaults(engine) -> list:
    """Add project-specific schedule defaults without changing attendance logs."""
    inspector = inspect(engine)
    if "projects" not in inspector.get_table_names():
        return []
    existing = {c["name"] for c in inspector.get_columns("projects")}
    additions = {'check_in_start': '07:00', 'check_in_end': '07:30', 'break_start': '12:00', 'break_end': '13:00', 'check_out_start': '17:00', 'check_out_end': '18:00'}
    added = []
    with engine.begin() as conn:
        for column, default in additions.items():
            if column not in existing:
                conn.execute(text(
                    f"ALTER TABLE projects ADD COLUMN {column} VARCHAR(5) NOT NULL DEFAULT '{default}'"
                ))
                added.append(column)
    return added


def ensure_fcm_columns(engine) -> list:
    """Add missing fcm_token columns to workers/managers on old databases.

    Column is nullable so existing rows need no default; new installs get the
    column from ``Base.metadata.create_all`` directly.
    """
    added = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())

    for table_name, columns in _FCM_COLUMN_ADDITIONS.items():
        if table_name not in tables:
            continue
        existing = {c["name"] for c in inspector.get_columns(table_name)}
        missing = {c: ddl for c, ddl in columns.items() if c not in existing}
        if not missing:
            continue
        with engine.begin() as conn:
            for col, ddl in missing.items():
                conn.execute(
                    text("ALTER TABLE %s ADD COLUMN %s %s" % (table_name, col, ddl))
                )
                added.append(f"{table_name}.{col}")
    return added


def ensure_attendance_columns(engine) -> list:
    """Add manager attendance support to attendance_logs on old databases.

    Adds a nullable ``manager_id`` column and (on PostgreSQL) drops the
    NOT NULL constraint on ``worker_id`` so a manager can clock in without
    a worker profile. SQLite cannot alter NOT NULL constraints in place, so
    manager check-in there is only available on fresh databases.
    """
    added = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    if "attendance_logs" not in tables:
        return added

    existing = {c["name"] for c in inspector.get_columns("attendance_logs")}
    additions = dict(_ATTENDANCE_COLUMN_ADDITIONS["attendance_logs"])
    if engine.dialect.name == "postgresql":
        # PostgreSQL does not coerce integer ``0`` to BOOLEAN in a DEFAULT
        # expression. The old SQLite-friendly DDL therefore aborted the whole
        # startup migration before later columns (including specialties) ran.
        additions["in_verified"] = "BOOLEAN NOT NULL DEFAULT FALSE"
    missing = {c: ddl for c, ddl in additions.items() if c not in existing}
    if missing:
        with engine.begin() as conn:
            for col, ddl in missing.items():
                conn.execute(
                    text("ALTER TABLE attendance_logs ADD COLUMN %s %s" % (col, ddl))
                )
                added.append(f"attendance_logs.{col}")

    # PostgreSQL: allow manager rows (worker_id NULL).
    if engine.dialect.name == "postgresql":
        with engine.begin() as conn:
            conn.execute(
                text("ALTER TABLE attendance_logs ALTER COLUMN worker_id DROP NOT NULL")
            )
    return added


def ensure_task_timestamp_columns(engine) -> list:
    """Add started_at / completed_at columns to the tasks table on old databases.

    Mirrors the Task model change: both columns are nullable timestamps, so
    existing rows need no default. The DDL type follows the dialect (DATETIME
    for SQLite, TIMESTAMP WITH TIME ZONE for PostgreSQL); the function is
    intentionally generic so the same code can run against both engines.
    """
    added = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    if "tasks" not in tables:
        return added

    is_postgres = engine.dialect.name == "postgresql"
    ddl_map = _POSTGRES_TASK_TIMESTAMP_DDL if is_postgres else _TASK_TIMESTAMP_COLUMNS
    existing = {c["name"] for c in inspector.get_columns("tasks")}
    missing = {c: ddl for c, ddl in ddl_map.items() if c not in existing}
    if not missing:
        return added

    with engine.begin() as conn:
        for col, ddl in missing.items():
            conn.execute(
                text("ALTER TABLE tasks ADD COLUMN %s %s" % (col, ddl))
            )
            added.append(f"tasks.{col}")
    return added


# SQLite accepts INTEGER / TEXT (affinity); PostgreSQL uses the same names.
_TASK_PROGRESS_COLUMNS = {
    "progress": "INTEGER",
    "completion_note": "TEXT",
}

_POSTGRES_TASK_PROGRESS_DDL = {
    "progress": "INTEGER",
    "completion_note": "TEXT",
}


def ensure_task_progress_columns(engine) -> list:
    """Add progress / completion_note columns to the tasks table on old databases.

    Mirrors the Task model change (C batch): both columns are nullable, so
    existing rows need no default and the ALTER is idempotent per column.
    The DDL type is identical for SQLite and PostgreSQL here; the dialect split
    is kept for symmetry with ensure_task_timestamp_columns and future-proofing.
    """
    added = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    if "tasks" not in tables:
        return added

    is_postgres = engine.dialect.name == "postgresql"
    ddl_map = _POSTGRES_TASK_PROGRESS_DDL if is_postgres else _TASK_PROGRESS_COLUMNS
    existing = {c["name"] for c in inspector.get_columns("tasks")}
    missing = {c: ddl for c, ddl in ddl_map.items() if c not in existing}
    if not missing:
        return added

    with engine.begin() as conn:
        for col, ddl in missing.items():
            conn.execute(
                text("ALTER TABLE tasks ADD COLUMN %s %s" % (col, ddl))
            )
            added.append(f"tasks.{col}")
    return added


def ensure_required_workers_column(engine) -> list:
    """Add optional task crew size without changing existing tasks."""
    inspector = inspect(engine)
    if "tasks" not in inspector.get_table_names():
        return []
    if "required_workers" in {c["name"] for c in inspector.get_columns("tasks")}:
        return []
    with engine.begin() as conn:
        qualifier = "IF NOT EXISTS " if engine.dialect.name == "postgresql" else ""
        conn.execute(text(f"ALTER TABLE tasks ADD COLUMN {qualifier}required_workers INTEGER"))
    return ["tasks.required_workers"]


def ensure_project_worker_membership(engine) -> list:
    """Add manager ownership and backfill legacy primary project memberships."""
    from app.models import ProjectWorker

    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    if not {"workers", "projects", "managers"}.issubset(tables):
        return []
    added = []
    with engine.begin() as conn:
        if "owner_manager_id" not in {c["name"] for c in inspector.get_columns("workers")}:
            qualifier = "IF NOT EXISTS " if conn.dialect.name == "postgresql" else ""
            conn.execute(text(f"ALTER TABLE workers ADD COLUMN {qualifier}owner_manager_id INTEGER REFERENCES managers(manager_id)"))
            added.append("workers.owner_manager_id")
        ProjectWorker.__table__.create(bind=conn, checkfirst=True)
        conn.execute(text("CREATE INDEX IF NOT EXISTS ix_project_workers_worker_id ON project_workers (worker_id)"))
        conn.execute(text("CREATE INDEX IF NOT EXISTS ix_workers_owner_manager_id ON workers (owner_manager_id)"))
        if conn.dialect.name == "postgresql":
            conn.execute(text("ALTER TABLE project_workers ENABLE ROW LEVEL SECURITY"))
        conn.execute(text("""
            UPDATE workers SET owner_manager_id =
              (SELECT manager_id FROM projects WHERE projects.project_id = workers.project_id)
            WHERE owner_manager_id IS NULL AND project_id IS NOT NULL
        """))
        conn.execute(text("""
            INSERT INTO project_workers (project_id, worker_id)
            SELECT project_id, worker_id FROM workers WHERE project_id IS NOT NULL
            ON CONFLICT (project_id, worker_id) DO NOTHING
        """))
    return added


def ensure_specialty_columns(engine) -> list:
    """Add optional worker/task specialty fields without touching old rows."""
    added = []
    inspector = inspect(engine)
    tables = {
        "workers": {"specialties": "JSON NOT NULL DEFAULT '[]'"},
        "tasks": {"required_specialty": "VARCHAR(50)"},
    }
    with engine.begin() as conn:
        for table, wanted in tables.items():
            existing = {column["name"] for column in inspector.get_columns(table)}
            for column, ddl in wanted.items():
                if column not in existing:
                    conn.execute(text(f"ALTER TABLE {table} ADD COLUMN {column} {ddl}"))
                    added.append(f"{table}.{column}")
    return added


def ensure_ai_decision_log_table(engine) -> bool:
    """Create the ``ai_decision_log`` table on databases that predate it.

    ``Base.metadata.create_all`` already creates missing tables, but this helper
    keeps the schema bootstrap explicit (and order-independent) so an old SQLite
    file or a fresh PostgreSQL instance both end up with the audit table before
    the AI endpoints write their first decision row. Safe to call repeatedly.
    Returns True when the table exists after the call.
    """
    table = models.AIDecisionLog.__table__
    inspector = inspect(engine)
    if table.name in set(inspector.get_table_names()):
        return True
    table.create(bind=engine, checkfirst=True)
    return True


# Composite index behind the decision-log analytics (project filter + time
# window + stage grouping). Mirrors models.AIDecisionLog.__table_args__.
_AI_DECISION_LOG_INDEX = {
    "name": "ix_ai_decision_log_project_created_stage",
    "columns": ("project_id", "created_at", "stage"),
}


def ensure_ai_decision_log_indexes(engine) -> list:
    """Add the composite (project_id, created_at, stage) index if it is missing.

    ``create_all`` only creates indexes for tables it creates itself, so a
    pre-existing ``ai_decision_log`` table never receives new model indexes.
    This helper closes that gap. It is idempotent twice over: the inspector check
    skips the DDL when the index already exists, and the statement itself uses
    ``CREATE INDEX IF NOT EXISTS`` (supported by SQLite and PostgreSQL) so a
    concurrent or repeated startup cannot fail either.

    Returns the list of index names created by this call (empty when the index
    was already there), which keeps the call safe to run on every boot.
    """
    created = []
    inspector = inspect(engine)
    if "ai_decision_log" not in set(inspector.get_table_names()):
        return created

    name = _AI_DECISION_LOG_INDEX["name"]
    existing = {idx.get("name") for idx in inspector.get_indexes("ai_decision_log")}
    if name in existing:
        return created

    columns = ", ".join(_AI_DECISION_LOG_INDEX["columns"])
    with engine.begin() as conn:
        conn.execute(
            text("CREATE INDEX IF NOT EXISTS %s ON ai_decision_log (%s)" % (name, columns))
        )
    created.append(name)
    return created


# Audit columns added to task_progress_logs over time so a privileged status
# move (reopen) records who did it and why.
_TASK_PROGRESS_LOG_AUDIT_COLUMNS = {
    "action": "VARCHAR(30)",
    "changed_by_id": "INTEGER",
    "changed_by_name": "VARCHAR(255)",
    "reason": "TEXT",
}


def ensure_task_progress_log_audit_columns(engine) -> list:
    """Add the reopen audit columns to task_progress_logs on old databases.

    All four columns are nullable, so existing timeline rows need no backfill and
    each ALTER is independent. Returns the list of added columns.
    """
    added = []
    inspector = inspect(engine)
    if "task_progress_logs" not in set(inspector.get_table_names()):
        return added

    existing = {c["name"] for c in inspector.get_columns("task_progress_logs")}
    missing = {
        col: ddl
        for col, ddl in _TASK_PROGRESS_LOG_AUDIT_COLUMNS.items()
        if col not in existing
    }
    if not missing:
        return added

    with engine.begin() as conn:
        for col, ddl in missing.items():
            conn.execute(
                text("ALTER TABLE task_progress_logs ADD COLUMN %s %s" % (col, ddl))
            )
            added.append(f"task_progress_logs.{col}")
    return added


# ────────────────── Common daily tasks / toolbox issues ──────────────────
def ensure_common_task_tables(engine) -> None:
    """Create ``common_task_instances`` and ``toolbox_issues`` if they are absent.

    ``Base.metadata.create_all`` already builds both on a fresh database. This
    migration exists for the deployed ones: it is written as
    ``CREATE TABLE/INDEX IF NOT EXISTS`` so it can run on every boot, side by side
    with existing tables, without dropping, truncating or rewriting a single row.

    DDL is dialect-specific only where identifiers differ (auto-increment column),
    because the service runs on SQLite locally and on Postgres when deployed.
    """
    dialect = engine.dialect.name
    if dialect == "postgresql":
        id_col = "SERIAL PRIMARY KEY"
        ts = "TIMESTAMP"
    else:
        id_col = "INTEGER PRIMARY KEY AUTOINCREMENT"
        ts = "DATETIME"

    statements = [
        f"""
        CREATE TABLE IF NOT EXISTS common_task_instances (
            instance_id {id_col},
            project_id INTEGER NOT NULL REFERENCES projects(project_id),
            task_kind VARCHAR(20) NOT NULL,
            work_date DATE NOT NULL,
            worker_id INTEGER REFERENCES workers(worker_id),
            status VARCHAR(20) NOT NULL DEFAULT 'pending',
            photo_path VARCHAR(500),
            completed_at {ts},
            completed_by INTEGER REFERENCES workers(worker_id),
            created_at {ts} DEFAULT CURRENT_TIMESTAMP
        )
        """,
        # NOTE: the unique index on (project_id, task_kind, work_date) is created
        # by ``ensure_inspection_schema`` instead.  It has to be partial on
        # ``worker_id``, and a deployed table only gains that column in the later
        # migration - creating the index here would fail on those databases.
        """
        CREATE INDEX IF NOT EXISTS ix_common_task_project_date
            ON common_task_instances (project_id, work_date)
        """,
        f"""
        CREATE TABLE IF NOT EXISTS toolbox_issues (
            issue_id {id_col},
            worker_id INTEGER NOT NULL REFERENCES workers(worker_id),
            project_id INTEGER REFERENCES projects(project_id),
            tool_name VARCHAR(200) NOT NULL,
            qty INTEGER NOT NULL DEFAULT 1,
            taken_at {ts} NOT NULL DEFAULT CURRENT_TIMESTAMP,
            take_photo_path VARCHAR(500),
            returned_at {ts},
            return_photo_path VARCHAR(500),
            status VARCHAR(20) NOT NULL DEFAULT 'taken'
        )
        """,
        """
        CREATE INDEX IF NOT EXISTS ix_toolbox_worker_status
            ON toolbox_issues (worker_id, status)
        """,
        """
        CREATE INDEX IF NOT EXISTS ix_toolbox_project_status
            ON toolbox_issues (project_id, status)
        """,
    ]
    with engine.begin() as conn:
        for stmt in statements:
            conn.execute(text(stmt))


# ────────────────── Request for Inspection schedule ──────────────────
_COMMON_TASK_TABLE = "common_task_instances"
_LEGACY_COMMON_TASK_UNIQUE = "uq_common_task_project_kind_date"


def ensure_inspection_schema(engine) -> list:
    """Bring ``common_task_instances`` and the roster table up to date in place.

    Three separate things had to change for the per-foreman inspection task, and
    each is handled independently so a partially migrated database still boots:

    1. ``common_task_instances.worker_id`` does not exist on deployed databases.
       Nullable, so no backfill: every existing row is a site-wide job.
    2. The old *plain* unique index ``(project_id, task_kind, work_date)`` would
       reject the second foreman's row for the same day (only one NULL-distinct
       row was ever needed before). It is dropped and re-created as two partial
       indexes, one for site-wide rows and one per worker.
    3. ``inspection_workers`` is a brand new table; ``create_all`` builds it on a
       fresh install, this covers the deployed ones.

    Nothing here rewrites or deletes data. Returns the list of changes applied so
    the startup log can show what actually happened.
    """
    dialect = engine.dialect.name
    applied = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    if _COMMON_TASK_TABLE not in tables:
        return applied

    is_postgres = dialect == "postgresql"
    ts = "TIMESTAMP WITH TIME ZONE" if is_postgres else "DATETIME"

    existing_cols = {c["name"] for c in inspector.get_columns(_COMMON_TASK_TABLE)}
    if "worker_id" not in existing_cols:
        with engine.begin() as conn:
            conn.execute(
                text(
                    f"ALTER TABLE {_COMMON_TASK_TABLE} ADD COLUMN "
                    "worker_id INTEGER REFERENCES workers(worker_id)"
                )
            )
        applied.append(f"{_COMMON_TASK_TABLE}.worker_id")

    # Index surgery: the legacy definition is not partial, so it must go before
    # the inspection rows can coexist.  On PostgreSQL a UNIQUE constraint *owns*
    # its index, so plain DROP INDEX raises DependentObjectsStillExist - the
    # constraint has to be dropped first.  Both names are tried and both are
    # best-effort, so a database that never had either still boots.
    legacy_names = (
        _LEGACY_COMMON_TASK_UNIQUE,
        f"{_COMMON_TASK_TABLE}_project_id_task_kind_work_date_key",
    )
    if is_postgres:
        for name in legacy_names:
            with engine.begin() as conn:
                try:
                    conn.execute(
                        text(
                            f"ALTER TABLE {_COMMON_TASK_TABLE} "
                            f"DROP CONSTRAINT IF EXISTS {name}"
                        )
                    )
                except Exception:
                    pass
    for name in legacy_names:
        with engine.begin() as conn:
            try:
                conn.execute(text(f"DROP INDEX IF EXISTS {name}"))
            except Exception:
                pass

    with engine.begin() as conn:
        conn.execute(
            text(
                f"CREATE UNIQUE INDEX IF NOT EXISTS {_LEGACY_COMMON_TASK_UNIQUE} "
                f"ON {_COMMON_TASK_TABLE} (project_id, task_kind, work_date) "
                "WHERE worker_id IS NULL"
            )
        )
        conn.execute(
            text(
                "CREATE UNIQUE INDEX IF NOT EXISTS uq_common_task_project_kind_date_worker "
                f"ON {_COMMON_TASK_TABLE} (project_id, task_kind, work_date, worker_id) "
                "WHERE worker_id IS NOT NULL"
            )
        )
        conn.execute(
            text(
                "CREATE INDEX IF NOT EXISTS ix_common_task_worker_date "
                f"ON {_COMMON_TASK_TABLE} (worker_id, work_date)"
            )
        )
    applied.append("common_task_instances.unique_indexes")

    if "inspection_workers" not in tables:
        with engine.begin() as conn:
            id_col = "SERIAL PRIMARY KEY" if is_postgres else "INTEGER PRIMARY KEY AUTOINCREMENT"
            conn.execute(
                text(
                    f"""
                    CREATE TABLE IF NOT EXISTS inspection_workers (
                        id {id_col},
                        project_id INTEGER NOT NULL REFERENCES projects(project_id),
                        worker_id INTEGER NOT NULL REFERENCES workers(worker_id),
                        assigned_by INTEGER REFERENCES managers(manager_id),
                        is_active BOOLEAN NOT NULL DEFAULT {'TRUE' if is_postgres else '1'},
                        created_at {ts} DEFAULT CURRENT_TIMESTAMP,
                        CONSTRAINT uq_inspection_project_worker UNIQUE (project_id, worker_id)
                    )
                    """
                )
            )
            conn.execute(
                text(
                    "CREATE INDEX IF NOT EXISTS ix_inspection_workers_project_active "
                    "ON inspection_workers (project_id, is_active)"
                )
            )
        applied.append("inspection_workers")
    return applied


def ensure_file_categories(engine) -> list:
    """Map every stored ``files.file_category`` onto the four Files folders.

    The mapping itself lives in :mod:`app.file_categories` (``LEGACY_MAP``) and was
    derived from the values actually present in the production database —
    ``photos`` and ``documents`` — plus ``attachment``, which is what the upload
    path used to write by default. Anything unrecognised is reported back instead
    of being guessed at, so a surprise value shows up in the startup log rather
    than silently becoming the wrong folder.

    Idempotent: once a value is one of the four targets it is left alone.
    """
    from app.file_categories import DEFAULT_CATEGORY, FILE_CATEGORIES, LEGACY_MAP

    applied = []
    inspector = inspect(engine)
    if "files" not in set(inspector.get_table_names()):
        return applied
    existing_cols = {c["name"] for c in inspector.get_columns("files")}
    if "file_category" not in existing_cols:
        return applied

    with engine.begin() as conn:
        rows = conn.execute(
            text("SELECT file_category, COUNT(*) FROM files GROUP BY file_category")
        ).fetchall()
        unknown = []
        for value, count in rows:
            if value in FILE_CATEGORIES:
                continue
            target = LEGACY_MAP.get(str(value or "").strip().lower())
            if target is None:
                if value is None or str(value).strip() == "":
                    target = DEFAULT_CATEGORY
                else:
                    unknown.append(f"{value!r} ({count} rows)")
                    continue
            conn.execute(
                text("UPDATE files SET file_category = :new WHERE file_category = :old"),
                {"new": target, "old": value},
            )
            applied.append(f"{value} -> {target} ({count} rows)")
    if unknown:
        applied.append("UNMAPPED (left untouched): " + ", ".join(unknown))
    return applied


# ────────────────── Performance indexes ──────────────────
# Composite indexes behind the list endpoints that filter on an ownership/scope
# column and then sort by time. ``create_all`` only creates indexes for tables it
# creates itself, so a pre-existing database never receives a new one; these are
# added explicitly. Every entry is (table, index name, columns) and is skipped
# when the table or a column is missing, so the helper is safe on an old schema.
_PERFORMANCE_INDEXES = (
    ("tasks", "ix_tasks_project_status", ("project_id", "status")),
    ("tasks", "ix_tasks_worker_status", ("assigned_worker_id", "status")),
    ("tasks", "ix_tasks_project_due_date", ("project_id", "due_date")),
    ("task_workers", "ix_task_workers_worker", ("worker_id",)),
    ("task_progress_logs", "ix_task_progress_logs_task_log", ("task_id", "log_id")),
    ("attendance_logs", "ix_attendance_logs_project_check_in", ("project_id", "check_in_time")),
    ("attendance_logs", "ix_attendance_logs_worker_check_in", ("worker_id", "check_in_time")),
    ("files", "ix_files_project_category", ("project_id", "file_category")),
    ("files", "ix_files_project_created", ("project_id", "created_at")),
    ("notifications", "ix_notifications_manager_created", ("manager_id", "created_at")),
    ("notifications", "ix_notifications_manager_unread", ("manager_id", "is_read")),
    ("worker_notifications", "ix_worker_notifications_worker_created", ("worker_id", "created_at")),
    ("worker_notifications", "ix_worker_notifications_worker_unread", ("worker_id", "is_read")),
    ("common_task_instances", "ix_common_task_project_date_kind", ("project_id", "work_date", "task_kind")),
)


def ensure_performance_indexes(engine) -> list:
    """Create the missing read-path indexes; returns the names that were added.

    Only indexes are touched - no column, row or constraint is modified - and the
    statement uses ``CREATE INDEX IF NOT EXISTS`` (supported by SQLite and
    PostgreSQL) so a repeated or concurrent startup cannot fail.
    """
    created = []
    inspector = inspect(engine)
    tables = set(inspector.get_table_names())
    cache = {}
    for table, name, columns in _PERFORMANCE_INDEXES:
        if table not in tables:
            continue
        if table not in cache:
            cache[table] = {
                column["name"] for column in inspector.get_columns(table)
            }
        if not set(columns).issubset(cache[table]):
            # An older schema without the column: leave it to the column helpers.
            continue
        if name in {index.get("name") for index in inspector.get_indexes(table)}:
            continue
        column_sql = ", ".join(columns)
        with engine.begin() as conn:
            conn.execute(
                text(f"CREATE INDEX IF NOT EXISTS {name} ON {table} ({column_sql})")
            )
        created.append(name)
    return created


def ensure_token_version_columns(engine) -> list:
    """Add the JWT revocation counter to the manager and worker tables.

    ``token_version`` is embedded in every access token and compared on each
    request, so bumping it logs the account out everywhere (worker removal,
    password reset). Rows written before this migration read as 0 through the
    column default, which means tokens issued earlier stay valid until the next
    bump - exactly the behaviour we want during a rolling deploy.
    """
    added = []
    inspector = inspect(engine)
    existing_tables = set(inspector.get_table_names())
    with engine.begin() as conn:
        for table in ("managers", "workers"):
            if table not in existing_tables:
                continue
            columns = {column["name"] for column in inspector.get_columns(table)}
            if "token_version" not in columns:
                conn.execute(
                    text(
                        f"ALTER TABLE {table} "
                        "ADD COLUMN token_version INTEGER NOT NULL DEFAULT 0"
                    )
                )
                added.append(f"{table}.token_version")
    return added


def ensure_notification_dedupe_key(engine) -> list:
    """Add ``notifications.dedupe_key`` and its unique index.

    The index is what makes the overdue sweep idempotent under concurrency: the
    sweep inserts with a key such as ``task_overdue:42:2026-12-21`` and the
    second worker's INSERT fails on the constraint instead of pushing a second
    notification. Column and index are both created only when missing, and the
    index is created with ``IF NOT EXISTS`` so parallel startups cannot race.
    """
    added = []
    inspector = inspect(engine)
    existing_tables = set(inspector.get_table_names())
    if "notifications" not in existing_tables:
        return added
    columns = {column["name"] for column in inspector.get_columns("notifications")}
    with engine.begin() as conn:
        if "dedupe_key" not in columns:
            conn.execute(
                text("ALTER TABLE notifications ADD COLUMN dedupe_key VARCHAR(200)")
            )
            added.append("notifications.dedupe_key")
        conn.execute(
            text(
                "CREATE UNIQUE INDEX IF NOT EXISTS ix_notifications_dedupe_key "
                "ON notifications (dedupe_key)"
            )
        )
    return added


def ensure_manager_rename(engine) -> list:
    """Rename the supervisor role to manager across the whole schema.

    The account table (``supervisors`` -> ``managers``), its primary key
    (``supervisor_id`` -> ``manager_id``) and every referencing column move to
    the new name, and stored role values ``site_supervisor`` become
    ``site_manager`` so authorisation checks match accounts created earlier.

    This helper must run *before* ``Base.metadata.create_all``: create_all would
    otherwise build an empty ``managers`` table next to the populated
    ``supervisors`` one and every existing account would look lost. Renaming a
    table or column makes both SQLite and PostgreSQL rewrite the foreign keys
    that point at it, so no constraint is rebuilt by hand.
    """
    done = []
    inspector = inspect(engine)
    existing_tables = set(inspector.get_table_names())
    if "supervisors" not in existing_tables:
        # Fresh database (create_all builds "managers") or already renamed.
        return done
    if "managers" in existing_tables:
        # A boot with the new code already ran create_all and left an empty
        # placeholder behind. Drop it so the rename can carry the rows over.
        with engine.begin() as conn:
            rows = conn.execute(text("SELECT COUNT(*) FROM managers")).scalar() or 0
            if rows:
                raise RuntimeError(
                    "both 'supervisors' and a populated 'managers' table exist; "
                    "merge the accounts by hand before starting the API"
                )
            conn.execute(text("DROP TABLE managers"))
        done.append("drop empty managers placeholder")

    parent_columns = {column["name"] for column in inspector.get_columns("supervisors")}
    child_tables = []
    for table in sorted(existing_tables):
        if table == "supervisors":
            continue
        try:
            columns = {column["name"] for column in inspector.get_columns(table)}
        except Exception:  # views / system tables are not ours to touch
            continue
        if "supervisor_id" in columns:
            child_tables.append(table)

    with engine.begin() as conn:
        # 1. Child foreign-key columns first: they still point at
        #    supervisors(supervisor_id), which exists throughout.
        for table in child_tables:
            conn.execute(
                text(f"ALTER TABLE {table} RENAME COLUMN supervisor_id TO manager_id")
            )
            done.append(f"{table}.manager_id")
        # 2. Parent table, then its primary key column.
        conn.execute(text("ALTER TABLE supervisors RENAME TO managers"))
        done.append("managers")
        if "supervisor_id" in parent_columns:
            conn.execute(
                text("ALTER TABLE managers RENAME COLUMN supervisor_id TO manager_id")
            )
            done.append("managers.manager_id")

    with engine.begin() as conn:
        result = conn.execute(
            text("UPDATE managers SET role = 'site_manager' WHERE role = 'site_supervisor'")
        )
        if result.rowcount:
            done.append(f"role rows updated: {result.rowcount}")
    return done
