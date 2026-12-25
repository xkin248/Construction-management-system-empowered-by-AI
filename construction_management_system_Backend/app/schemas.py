from pydantic import BaseModel, Field, ConfigDict, EmailStr, BeforeValidator, StringConstraints
from typing import Annotated, Optional, List, Dict, Any, Literal
from datetime import date, datetime

from app.trade_levels import normalise_trade
from app.specialties import normalise_specialty, normalise_specialties
from app.file_categories import (
    DEFAULT_CATEGORY as DEFAULT_FILE_CATEGORY,
    normalise as normalise_file_category,
)

# Trade / skill level accepted on write. Only the four stored levels pass
# (general worker / semi skilled worker / skilled worker / foreman); legacy
# fine-grained values and their aliases are normalised on the way in, unknown
# values are rejected with a readable 422 instead of being stored.
# Deliberately NOT used on the *Out models: read paths must stay tolerant of
# historical rows that still hold an old fine-grained trade string.
TradeLevel = Annotated[Optional[str], BeforeValidator(normalise_trade)]
Specialty = Annotated[Optional[str], BeforeValidator(normalise_specialty)]
SpecialtyList = Annotated[List[str], BeforeValidator(normalise_specialties)]

# 1. Manager
class ManagerBase(BaseModel):
    full_name: str = Field(..., max_length=100)
    email: EmailStr
    phone: Optional[str] = Field(None, max_length=50)
    role: Optional[str] = "site_manager"
class ManagerCreate(ManagerBase):
    password: str = Field(..., min_length=6, max_length=100)
class ManagerOut(ManagerBase):
    # Existing installations may use a short login name (for example
    # ``admin123``) instead of a mailbox. It is safe to expose that identifier
    # as text on reads; only creation/registration keeps the EmailStr check.
    email: str
    manager_id: int; created_at: Optional[datetime] = None
    model_config = ConfigDict(from_attributes=True)

# 2. Project
class ProjectBase(BaseModel):
    project_name: str = Field(..., max_length=200)
    location_address: str = Field(..., max_length=500)
    start_date: Optional[date] = None
    end_date: Optional[date] = None
    status: Optional[str] = "planning"
    progress: Optional[float] = Field(0.0, ge=0, le=100)
    manager_id: Optional[int] = None
    center_lat: Optional[float] = 3.1390
    center_lng: Optional[float] = 101.6869
    fence_radius: Optional[float] = 5000.0
class ProjectCreate(ProjectBase): pass
class ProjectOut(ProjectBase):
    project_id: int; manager: Optional[ManagerOut] = None
    model_config = ConfigDict(from_attributes=True)

# 3. Worker
class WorkerBase(BaseModel):
    name: str = Field(..., max_length=100)
    ic_number: Optional[str] = Field(None, max_length=50)
    phone: Optional[str] = Field(None, max_length=50)
    trade: Optional[str] = Field(None, max_length=100)
    specialties: List[str] = Field(default_factory=list)
    project_id: Optional[int] = None
    has_safety_training: Optional[bool] = False
    is_safety_officer: Optional[bool] = False
class WorkerCreate(WorkerBase):
    # Redeclared so every write path (POST /workers, PUT /workers/{id}) goes
    # through the four-level validation. WorkerBase keeps a plain string because
    # WorkerOut inherits it and must still read historical fine-grained values.
    trade: TradeLevel = None
    specialties: SpecialtyList = Field(default_factory=list)
class SkillLevelChangeIn(BaseModel):
    """Body of PATCH /manager/workers/{worker_id}/skill-level.

    ``direction`` is the only accepted field and it is a closed vocabulary:
    anything else is rejected by FastAPI/Pydantic with 422 before the handler
    runs, which is the documented contract for illegal input.
    """
    direction: Literal["promote", "demote"]

class SkillLevelChangeOut(BaseModel):
    """Result of a one-step skill level change (both values are four-level)."""
    worker_id: int
    name: str
    trade: str
    previous_trade: str

class WorkerOut(WorkerBase):
    worker_id: int; project: Optional[ProjectOut] = None
    email: Optional[str] = None
    role: Optional[str] = None
    created_at: Optional[datetime] = None
    model_config = ConfigDict(from_attributes=True)

# Worker Auth Schemas
class WorkerAuthBase(BaseModel):
    name: str = Field(..., max_length=100)
    email: EmailStr
    phone: Optional[str] = Field(None, max_length=50)
    ic_number: Optional[str] = Field(None, max_length=50)
    # Deliberately unvalidated here: WorkerAuthOut inherits this base and must
    # keep reading historical rows (e.g. the old fine-grained trades). The write
    # path re-declares the field with TradeLevel in WorkerAuthCreate below.
    trade: Optional[str] = Field(None, max_length=100)
    specialties: List[str] = Field(default_factory=list)
    project_id: Optional[int] = None
    role: str = "worker"
class WorkerAuthCreate(WorkerAuthBase):
    # Existing worker records may have no IC number, but newly registered
    # accounts must provide one. Strip whitespace before checking its length.
    ic_number: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=50)]
    password: str = Field(..., min_length=6, max_length=100)
    # Required by the public registration endpoint.  A signed-in site
    # manager may create an account on a worker's behalf without it.
    otp_code: Optional[str] = Field(None, pattern=r"^\d{6}$")
    # Registration is the third trade write path (POST /auth/register/worker).
    trade: TradeLevel = None
    specialties: SpecialtyList = Field(default_factory=list)
class WorkerAuthOut(WorkerAuthBase):
    # Legacy/local-test login identifiers are not necessarily email addresses.
    # Keep input validation strict, but never turn a valid account response
    # into a server error merely because its identifier has no "@".
    email: str
    worker_id: int
    created_at: Optional[datetime] = None
    model_config = ConfigDict(from_attributes=True)


class OtpRequest(BaseModel):
    email: EmailStr


class OtpRequestOut(BaseModel):
    message: str
    expires_in_seconds: int


class PasswordReset(BaseModel):
    email: EmailStr
    otp_code: str = Field(..., pattern=r"^\d{6}$")
    password: str = Field(..., min_length=6, max_length=100)

# Unified current user wrapper (can hold either Manager or Worker)
class CurrentUser(BaseModel):
    user_type: str    # "manager" or "worker"
    id: int
    email: str
    name: str
    role: str
    phone: Optional[str] = None
    manager_id: Optional[int] = None
    worker_id: Optional[int] = None
    model_config = ConfigDict(from_attributes=True)

# 4. Attendance (GPS geofence check-in)
class CheckInReq(BaseModel):
    worker_id: int; project_id: int; lat: float; lng: float
class CheckOutReq(BaseModel):
    attendance_id: int; lat: float; lng: float
class HeartbeatReq(BaseModel):
    attendance_id: int; lat: float; lng: float
class AttendanceOut(BaseModel):
    attendance_id: int; worker_id: Optional[int] = None; manager_id: Optional[int] = None
    worker_name: Optional[str] = None
    project_id: int
    check_in_time: Optional[datetime] = None
    check_out_time: Optional[datetime] = None
    in_distance_m: Optional[float] = None
    out_distance_m: Optional[float] = None
    status: str
    out_of_fence_count: int = 0
    last_heartbeat_time: Optional[datetime] = None
    device_info: Optional[str] = None
    device_type: Optional[str] = None
    ip_address: Optional[str] = None
    # On-site selfie evidence (filled by the router from the stored path so the
    # client can review the picture without knowing the storage layout).
    in_photo_url: Optional[str] = None
    out_photo_url: Optional[str] = None
    model_config = ConfigDict(from_attributes=True)

# Worker check-in with device info
class WorkerCheckInReq(BaseModel):
    project_id: int
    lat: float
    lng: float
    device_info: Optional[str] = None
    device_type: Optional[str] = None
    device_id: Optional[str] = None
    # Live camera capture, base64 (raw or data-URL). Mandatory: the router
    # rejects the request when it is missing, for workers and site managers
    # alike, so a check-in always carries proof of presence on site.
    photo_base64: Optional[str] = None
    photo_mime_type: Optional[str] = None
    # Anti-fraud hints sent by the client. All optional so an older app build
    # that never heard of them still checks in: the server then simply cannot
    # evaluate that signal, it does not reject the request.
    # ``accuracy_m`` is the GPS horizontal accuracy radius in metres,
    # ``is_mock_location`` the OS mock-provider flag, and ``photo_taken_at`` the
    # moment the selfie was captured (checked against server time so a replayed
    # gallery picture is refused).
    accuracy_m: Optional[float] = None
    is_mock_location: Optional[bool] = None
    photo_taken_at: Optional[datetime] = None
class WorkerCheckOutReq(BaseModel):
    lat: float
    lng: float
    device_info: Optional[str] = None
    device_type: Optional[str] = None
    # Optional at check-out: the geofence still applies, the photo is stored as
    # extra evidence when the client can take one.
    photo_base64: Optional[str] = None
    photo_mime_type: Optional[str] = None
    # Same optional anti-fraud hints as the check-in body (see WorkerCheckInReq).
    accuracy_m: Optional[float] = None
    is_mock_location: Optional[bool] = None
    photo_taken_at: Optional[datetime] = None

# Worker Task Board (AI-assigned tasks for a specific worker)
class WorkerTaskItem(BaseModel):
    task_id: int
    task_name: str
    description: Optional[str] = None
    project_id: int
    project_name: str
    priority: str
    status: str
    due_date: Optional[date] = None
    ai_confidence: Optional[float] = None
    assigned_at: Optional[datetime] = None
    part_section: Optional[str] = None
    work_instructions: Optional[str] = None
    # Exposed so the worker board can render a progress bar consistent with the
    # detail page instead of guessing from the status label alone.
    progress: int = 0
class WorkerTaskBoardResponse(BaseModel):
    worker_id: int
    worker_name: str
    last_updated: datetime
    tasks: List[WorkerTaskItem]
    summary: Optional[str] = None
    alert: Optional[str] = None
    ai_generated: bool = True

# 5. Task + AI Match
class WorkerRef(BaseModel):
    """Lightweight worker summary embedded in task responses (assigned_workers)."""
    worker_id: int
    name: str
    trade: Optional[str] = None

class TaskBase(BaseModel):
    task_name: str = Field(..., max_length=200)
    description: Optional[str] = None
    assigned_worker_id: Optional[int] = None
    worker_ids: Optional[List[int]] = None   # multi-worker assignment (replaces the full list when set)
    project_id: int
    priority: Optional[str] = "medium"
    status: Optional[str] = "pending"
    # Deliberately unvalidated here: TaskOut inherits this base and must keep
    # reading historical rows; TaskCreate re-declares the field with TradeLevel.
    trade: Optional[str] = None  # canonical trade selected by the user (optional)
    required_specialty: Optional[str] = None
    required_workers: Optional[int] = Field(None, ge=1, le=20)
    due_date: Optional[date] = None
    ai_confidence: Optional[float] = Field(None, ge=0, le=1)
    started_at: Optional[datetime] = None
    completed_at: Optional[datetime] = None
    progress: Optional[int] = Field(None, ge=0, le=100)  # manager-set 0-100; None falls back to status-derived value
    completion_note: Optional[str] = None  # mandatory note captured when the task is completed
class TaskCreate(TaskBase):
    # Task trade is the required skill level of the task; validated so the AI
    # matcher never receives a value outside the four levels.
    trade: TradeLevel = None
    required_specialty: Specialty = None
class TaskOut(TaskBase):
    task_id: int; assigned_worker: Optional[WorkerOut] = None; project: Optional[ProjectOut] = None
    completion_assignee_worker_id: Optional[int] = None
    assigned_workers: List[WorkerRef] = []      # full multi-worker list (worker_id/name/trade)
    model_config = ConfigDict(from_attributes=True)
class TaskProgressLogOut(BaseModel):
    """One timeline entry of a task's status/progress history."""
    log_id: int
    task_id: int
    from_status: Optional[str] = None
    to_status: Optional[str] = None
    note: Optional[str] = None
    # Audit fields: set for privileged moves (reopen), empty for automatic
    # status/progress entries.
    action: Optional[str] = None
    changed_by_id: Optional[int] = None
    changed_by_name: Optional[str] = None
    reason: Optional[str] = None
    created_at: datetime
    model_config = ConfigDict(from_attributes=True)
class AIMatchResult(BaseModel):
    worker_id: int; worker_name: str; trade: str; match_score: float; reason: str
    active_task_count: int = 0
    other_project_task_count: int = 0
    matched_specialty: Optional[str] = None

class AIMatchContext(BaseModel):
    task_name: str = Field("", max_length=200)
    description: str = Field("", max_length=10000)
    task_id: Optional[int] = None

# 6. (Issue and Daily Report were retired: the manager no longer files a
#    daily report and defects are tracked as Toolbox issues / task notes only.)

# 7. Dashboard KPI
class DashboardKPI(BaseModel):
    total_projects: int; ongoing_projects: int; completed_projects: int
    total_workers: int; today_attendance: int; pending_tasks: int
    completed_tasks: int = 0; in_progress_tasks: int = 0

# 9. Worker + today's attendance status (for the Workers list/board screen)
class WorkerWithStatus(WorkerOut):
    today_status: str = "absent"           # present / late / absent (derived from today's AttendanceLog)
    check_in_time: Optional[datetime] = None
    check_out_time: Optional[datetime] = None
    hours_today: Optional[float] = None

# 10. Attendance summary (for the manager-facing Attendance table, distinct from the
# worker's own GPS check-in flow in /attendance/check-in etc.)
class AttendanceSummary(BaseModel):
    total: int; present: int; late: int; absent: int
    rows: List[WorkerWithStatus]

# 11. Settings (single company-wide row; geofence lives on Project, users on Manager)
class SettingsBase(BaseModel):
    company_name: str = "BuildSmart Construction Sdn Bhd"
    system_language: str = "English"
    timezone: str = "Asia/Kuala_Lumpur (UTC+8)"
    date_format: str = "DD/MM/YYYY"
    work_start: str = "08:00 AM"
    work_end: str = "05:00 PM"
    late_threshold: str = "08:30 AM"
    notif_attendance: bool = True
    notif_task_overdue: bool = True
    notif_budget: bool = True
    notif_daily_summary: bool = False
    notif_weekly_report: bool = False
    # Attendance time windows (24h "HH:MM") — editable from Settings > Attendance
    check_in_start: str = "08:00"
    check_in_end: str = "17:00"
    check_out_start: str = "08:00"
    check_out_end: str = "17:00"
    break_start: str = "12:00"
    break_end: str = "13:00"
class SettingsUpdate(SettingsBase): pass
class SettingsOut(SettingsBase):
    id: int
    model_config = ConfigDict(from_attributes=True)

# 12. Users & Roles (thin wrapper over Manager for the settings screen)
class UserInvite(BaseModel):
    full_name: str; email: EmailStr; role: str = "site_manager"
    password: str = Field(..., min_length=6, max_length=100)
class UserRoleUpdate(BaseModel):
    role: str


# 13. File Management
# The four drawers live in one place so the API, the migration and the phone
# agree. Writes accept only those four (plus the documented legacy aliases,
# which are folded into them); reads stay tolerant because rows written before
# the change are migrated separately.
FileCategory = Annotated[Optional[str], BeforeValidator(normalise_file_category)]


class FileBase(BaseModel):
    original_name: str = Field(..., max_length=500)
    file_category: str = Field(DEFAULT_FILE_CATEGORY, max_length=50)
    project_id: Optional[int] = None

class FileCreate(FileBase):
    file_category: FileCategory = None

class FileUpdate(BaseModel):
    original_name: Optional[str] = Field(None, max_length=500)
    file_category: FileCategory = None
    project_id: Optional[int] = None

class FileOut(FileBase):
    file_id: int
    stored_name: str
    file_path: str
    file_size: int
    mime_type: str
    thumbnail_path: Optional[str] = None
    uploaded_by: int
    created_at: datetime
    updated_at: datetime
    model_config = ConfigDict(from_attributes=True)

class FileLinkBase(BaseModel):
    file_id: int
    entity_type: str = Field(..., max_length=50)
    entity_id: int

class FileLinkCreate(FileLinkBase):
    pass

class FileLinkOut(FileLinkBase):
    link_id: int
    created_at: datetime
    model_config = ConfigDict(from_attributes=True)


class AITaskAnalysisRequest(BaseModel):
    task_id: Optional[int] = None
    task_name: Optional[str] = None
    description: Optional[str] = None
    trade: Optional[str] = None
    project_id: int
    same_project_only: bool = False

class AITaskAnalysisResponse(BaseModel):
    suggested_workers: List[Dict[str, Any]]
    estimated_duration: Optional[str] = None
    priority_suggestion: Optional[str] = None
    safety_notes: Optional[str] = None
    # Decision transparency: lets the UI tell an unsure verdict (skip / low
    # confidence) apart from a normal one without guessing from worker lists.
    matched_trades: List[str] = []
    low_confidence: bool = False
    assignable: bool = True
    confidence: Optional[float] = None
    decision_source: Optional[str] = None
    llm_used: bool = False
    llm_reason: Optional[str] = None
    notice: Optional[str] = None

class AIAutoAssignRequest(BaseModel):
    project_id: Optional[int] = None
    task_ids: Optional[List[int]] = None
    dry_run: bool = True
    top_k: int = 3
    same_project_only: bool = True

class AIAutoAssignItem(BaseModel):
    task_id: int
    task_name: str
    assigned_worker_id: Optional[int] = None
    assigned_worker_ids: List[int] = []
    suggested_workers: List[Dict[str, Any]] = []
    ai_used: bool = False
    skipped: bool = False
    skip_reason: Optional[str] = None
    required_count: Optional[int] = None
    skill_eligible_count: Optional[int] = None
    eligible_count: Optional[int] = None
    detected_specialty: Optional[str] = None
    specialty_source: Optional[str] = None
    undo_assignment_links: Optional[List[int]] = None
    undo_worker_ids: Optional[List[int]] = None
    undo_progress_log_id: Optional[int] = None
    undo_status: Optional[str] = None
    undo_progress: Optional[int] = None
    # Why this verdict was produced: "rule" / "semantic" / "llm" / "skip".
    # Exposed so the app can show *how* the worker was chosen instead of a bare
    # name, and so a degraded (rule-only) run is visible rather than hidden.
    trade: Optional[str] = None
    decision_source: Optional[str] = None
    confidence: Optional[float] = None
    llm_used: bool = False
    llm_reason: Optional[str] = None

class AIAutoAssignResponse(BaseModel):
    project_id: int
    dry_run: bool
    assignments: List[AIAutoAssignItem]


class UndoAutoAssignmentRequest(BaseModel):
    assignment_links: List[int] = Field(..., min_length=1, max_length=20)
    worker_ids: List[int] = Field(..., min_length=1, max_length=20)
    progress_log_id: int = Field(..., ge=0)
    status: str = Field(..., min_length=1, max_length=50)
    progress: Optional[int] = None

# 15. Notifications
class NotificationBase(BaseModel):
    notification_type: str = Field(..., max_length=50)
    title: str = Field(..., max_length=200)
    content: str
    related_entity_type: Optional[str] = Field(None, max_length=50)
    related_entity_id: Optional[int] = None

class NotificationCreate(NotificationBase):
    manager_id: int

class NotificationUpdate(BaseModel):
    is_read: Optional[bool] = None

class NotificationOut(NotificationBase):
    notification_id: int
    manager_id: int
    is_read: bool
    created_at: datetime
    read_at: Optional[datetime] = None
    model_config = ConfigDict(from_attributes=True)

class NotificationSettingBase(BaseModel):
    notif_attendance: bool = True
    notif_task_overdue: bool = True
    notif_task_assigned: bool = True
    notif_email: bool = False
    notif_push: bool = False

class NotificationSettingUpdate(NotificationSettingBase):
    pass

class NotificationSettingOut(NotificationSettingBase):
    setting_id: int
    manager_id: int
    model_config = ConfigDict(from_attributes=True)

class UnreadCountResponse(BaseModel):
    count: int


# ──────────────────────────────────────────────────────────────
#  16. AI Site Progress Prediction
# ──────────────────────────────────────────────────────────────
class ProgressMilestone(BaseModel):
    label: str
    predicted_progress: float

class VelocityInfo(BaseModel):
    weekly_tasks_completed: float
    remaining_tasks: int
    estimated_weeks_remaining: float

class AttendanceTrendInfo(BaseModel):
    avg_daily_7d: float
    avg_daily_14d: float
    avg_daily_30d: float
    declining: bool
    total_workers: int

class SiteProgressPrediction(BaseModel):
    project_id: int
    project_name: str
    generated_at: str
    current_progress: float
    scheduled_progress: Optional[float] = None
    progress_gap: Optional[float] = None
    estimated_days_remaining: int = 0
    planned_start_date: Optional[str] = None
    planned_end_date: Optional[str] = None
    predicted_completion_date: str
    trend: str  # ahead / on_track / behind / critical
    confidence: float
    ai_insights: str
    ai_used: bool
    velocity: VelocityInfo
    attendance_trend: AttendanceTrendInfo
    risk_factors: List[str] = []
    recommendations: List[str] = []
    milestones: List[ProgressMilestone] = []



# ══════════════════════════════════════════════════════════════════════════
# Common daily tasks (briefing / toolbox talk / housekeeping) + toolbox issues
# ══════════════════════════════════════════════════════════════════════════
class CommonTaskOut(BaseModel):
    """One day's common task for one project (read model).

    ``worker_id`` is ``None`` for the three site-wide jobs (briefing, toolbox
    talk, housekeeping).  The Request for Inspection job is per-foreman, so its
    rows carry the foreman's ``worker_id``/``worker_name`` instead.
    """
    instance_id: int
    project_id: int
    task_kind: str                      # briefing | toolbox | housekeeping | inspection
    work_date: date
    status: str                         # pending | done
    worker_id: Optional[int] = None     # set only for the per-foreman inspection job
    worker_name: Optional[str] = None
    photo_path: Optional[str] = None    # relative object key (not a public URL)
    photo_url: Optional[str] = None     # authenticated endpoint to replay it
    completed_at: Optional[datetime] = None
    completed_by: Optional[int] = None
    completed_by_name: Optional[str] = None


class CommonTaskCompleteIn(BaseModel):
    """Completion payload for a daily common task.

    ``photo_base64`` is deliberately mandatory with no fallback: the point of the
    digital checklist is that the briefing/housekeeping actually happened, and a
    camera photo is the only evidence the API is able to check.
    """
    photo_base64: str = Field(..., min_length=1)
    photo_mime_type: Optional[str] = None


class ToolboxItemIn(BaseModel):
    tool_name: str = Field(..., min_length=1, max_length=200)
    qty: int = Field(1, ge=1, le=100)


class ToolboxTakeIn(BaseModel):
    """Take several tools out at once, backed by a single shared photo."""
    project_id: Optional[int] = None
    items: List[ToolboxItemIn] = Field(..., min_length=1, max_length=50)
    photo_base64: str = Field(..., min_length=1)
    photo_mime_type: Optional[str] = None


class ToolboxReturnIn(BaseModel):
    """Return one or more previously taken tools, backed by one shared photo."""
    issue_ids: List[int] = Field(..., min_length=1, max_length=100)
    photo_base64: str = Field(..., min_length=1)
    photo_mime_type: Optional[str] = None


class ToolboxIssueOut(BaseModel):
    issue_id: int
    worker_id: int
    worker_name: Optional[str] = None
    project_id: Optional[int] = None
    tool_name: str
    qty: int
    status: str                          # taken | returned
    taken_at: Optional[datetime] = None
    returned_at: Optional[datetime] = None
    take_photo_url: Optional[str] = None
    return_photo_url: Optional[str] = None


# ──────────────────────────────────────────────────────────────────────────
# Request for Inspection roster (the fixed foreman list per project)
# ──────────────────────────────────────────────────────────────────────────
class InspectionRosterRow(BaseModel):
    """One foreman on a project's inspection roster."""
    id: int
    project_id: int
    worker_id: int
    worker_name: Optional[str] = None
    worker_trade: Optional[str] = None
    trade_level: Optional[str] = None
    is_active: bool = True
    assigned_by: Optional[int] = None
    created_at: Optional[datetime] = None


class InspectionRosterSetIn(BaseModel):
    """Replace a project's roster in one shot.

    The list is authoritative: foremen left out are deactivated (never deleted),
    so historical inspection tasks keep pointing at a real worker. An empty list
    therefore means "nobody is on the roster any more".
    """
    project_id: Optional[int] = None
    worker_ids: List[int] = Field(default_factory=list, max_length=200)
