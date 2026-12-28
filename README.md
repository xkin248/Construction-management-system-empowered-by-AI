# BuildSmart — Construction Management System Empowered by AI

BuildSmart is a construction site management system with a **FastAPI backend** and a **Flutter app** (Android, iOS, Web, Windows). Site managers run projects, workers, tasks, inspections and documents. Workers check in on site, receive tasks and submit evidence of progress. An AI layer suggests the trade a task needs and helps assign workers.

## Features

**Attendance**
- GPS geofenced check-in and check-out per project
- Mandatory live selfie at check-in
- Optional check-out photo; both events retain their actual recorded timestamps and location verdicts
- Anti-fraud checks: mock-location flag, photo taken too long ago, photo timestamp in the future
- Heartbeat location reports; check-in is cancelled after repeated time outside the fence
- Manager alert when a worker tries to check in outside the fence

**Projects and tasks**
- Projects with a map location and fence radius
- Tasks with progress logs, completion evidence photos, manager review and reopen history
- Task states `approved` and `completed` are both treated as finished
- Actual project progress is derived from task records and the periodically refreshed management dashboard
- Managers manually assign eligible workers from the managed roster; workers may be General Worker, Semi Skilled Worker, Skilled Worker, or Foreman
- Worker invitation codes to join a project
- Safe project deletion that also removes stored files

**Inspection and daily work**
- Request for Inspection with a foreman roster
- Daily common tasks: Take Toolbox, Return Toolbox, and Housekeeping, each with separate evidence

**Files**
- Four folders: Daily Site Photo, Drawings, Delivery Order, Request for Inspection
- Upload type is checked from the file contents, not only the declared type
- Short-lived signed download links

**Notifications**
- In-app feed and push notifications (Firebase Cloud Messaging)
- Overdue-task sweep that sends at most one alert per task per day

**AI**
- Trade matching from task text (keyword rules, a scikit-learn model and Google Gemini)
- AI Auto-Assign Worker, with manager review, modification, and undo of assignments
- Decision log and accuracy statistics

**Retired features**
- AI Progress Prediction is not an active product feature; progress is monitored from actual task records.
- Attendance Time Settings are not exposed or enforced.
- Morning Briefing is not generated or actionable; completed legacy evidence remains read-only where available.

**Accounts and security**
- Email OTP verification through Supabase Auth (registration and password reset)
- bcrypt passwords; login and OTP rate limits
- Token version: changing a password or removing a worker invalidates old logins immediately
- Roles: `worker` and `site_manager`

## Tech stack

| Layer | Technology |
|---|---|
| Backend | Python 3.11, FastAPI, SQLAlchemy, Pydantic |
| Database | PostgreSQL in production (`DATABASE_URL`), SQLite for local development |
| Auth | JWT, bcrypt, Supabase email OTP |
| Storage | Supabase Storage (private buckets), local `uploads/` for development |
| AI | scikit-learn models, Google Gemini |
| Push | Firebase Cloud Messaging |
| App | Flutter (Dio, flutter_map, geolocator, image_picker, secure storage) |
| Hosting | Render (Singapore), GitHub Actions |

## Repository layout

```
.
├── DESIGN.md
├── render.yaml
├── docs/                                   # feature scope, test reports, UAT checklist
├── .github/workflows/                      # APK, iOS, web builds and backend deploy
├── construction_management_system_Backend/
│   ├── app/
│   │   ├── main.py                         # app, startup, /health
│   │   ├── models.py, schemas.py
│   │   ├── routers/                        # auth, projects, attendance, files, ai, ...
│   │   ├── scheduler.py                    # overdue-task sweep
│   │   ├── photo_retention.py              # removes old rejected-attendance photos
│   │   └── project_deletion.py             # project delete with file cleanup
│   ├── data/                               # trade profiles and model files
│   ├── migrations/  reports/  scripts/
│   └── tests/                              # pytest suite
└── construction_management_system_Flutter/
    ├── lib/                                # screens, widgets, services, theme, l10n
    ├── android/  ios/  web/  windows/
    └── pubspec.yaml
```

## Getting started

### Backend

Requirements: Python 3.11.

```bash
cd construction_management_system_Backend
python -m venv .venv
source .venv/bin/activate          # Windows: .venv\Scripts\activate
pip install -r requirements.txt
cp .env.example .env               # then edit the values
python init_db.py                  # create tables
uvicorn app.main:app --reload --port 8000
```

- API docs: http://localhost:8000/docs
- Health check: http://localhost:8000/health

With no `DATABASE_URL`, a local SQLite file is used.

> **Run a single worker.** Rate-limit counters and the background sweeper live in process memory, so `--workers 1` is required until they move to shared storage. The `Dockerfile` already uses one worker.

### Flutter app

Requirements: Flutter 3.38 or newer (CI uses 3.38.3).

```bash
cd construction_management_system_Flutter
flutter pub get
flutter run --dart-define=BASE_URL=http://10.0.2.2:8000
```

| Where | BASE_URL |
|---|---|
| Android emulator | `http://10.0.2.2:8000` |
| Real device on the same Wi-Fi | `http://<your-computer-ip>:8000` |
| Production | your Render URL |

```bash
flutter build apk --release --dart-define=BASE_URL=<url>
flutter build web --release --dart-define=BASE_URL=<url>
```

## Configuration

Set these in `construction_management_system_Backend/.env`. Never commit this file. See `.env.example` for the full list.

| Variable | Purpose |
|---|---|
| `DATABASE_URL` | Database connection string |
| `SECRET_KEY` | JWT signing key, at least 32 characters in production |
| `APP_ENV` | `development` or `production` |
| `CORS_ALLOWED_ORIGINS` | Comma-separated web origins; `*` is rejected in production |
| `ACCESS_TOKEN_EXPIRE_MINUTES` | Login lifetime (default 720 = 12 hours) |
| `SUPABASE_URL`, `SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SECRET_KEY` | Email OTP and storage |
| `SUPABASE_STORAGE_BUCKET`, `SUPABASE_FILE_BUCKET` | Photo and document buckets |
| `GEMINI_API_KEY`, `GEMINI_MODEL` | AI language model |
| `FIREBASE_SERVICE_ACCOUNT_JSON` | Push notifications |
| `ATTENDANCE_PHOTO_MAX_AGE_MIN` | Reject selfies older than this (default 10) |
| `REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS` | Keep photos of rejected check-ins this long (default 7) |
| `FENCE_LEAVE_TOLERANCE_MIN`, `HEARTBEAT_INTERVAL_MIN` | Geofence behavior |
| `ENABLE_NOTIFY_SCHEDULER` | `0` disables the overdue-task sweep |
| `RATE_LIMIT_ENABLED` | `0` disables rate limiting (tests only) |
| `STORAGE_BACKEND` | `local` stores files on disk instead of Supabase |

### Email OTP setup (Supabase)

1. Authentication → Providers → turn on Email.
2. Authentication → Email Templates: edit **Confirm sign up** and **Magic Link** and put `{{ .Token }}` in the body, so the email contains a 6-digit code instead of a link.
3. Authentication → SMTP Settings: add your own SMTP provider. The built-in sender allows only a few emails per hour.
4. Set `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` on the backend.

## Roles

| Role | Can do |
|---|---|
| `site_manager` | Create projects, manage workers and tasks, review evidence, inspections, files, AI Auto-Assign, attendance, and notifications |
| `worker` | Check in and out, view assigned tasks, submit evidence, use toolbox and safety pages |

## Testing

```bash
cd construction_management_system_Backend
pip install -r requirements-dev.txt
pytest
```

```bash
cd construction_management_system_Flutter
flutter analyze
flutter test
```

## Deployment

The backend deploys to Render from `render.yaml`:

1. Create the service and fill in the variables marked as secret.
2. Set `APP_ENV=production`, a strong `SECRET_KEY` and explicit `CORS_ALLOWED_ORIGINS`.
3. A push to `main` that changes the backend triggers a deploy through GitHub Actions.
4. `/health` reports the database state, loaded AI models, storage mode and deployed commit.

Render's free plan sleeps when idle, so the first request after a pause can be slow.

## Documentation

More detail is in `docs/` (Chinese): implemented feature scope, feature updates, test reports, manual UAT checklist, and the iteration plan. Backend details are in `construction_management_system_Backend/README.md`.

## AI evaluation

Trade-matcher reports are in `construction_management_system_Backend/reports/`. Accuracy on the real holdout set and on synthetic data are measured separately; treat the holdout figures as the realistic ones.

## Security notes

- Never commit `.env`, service account files or `key.properties`.
- Keep the Supabase secret key and the Gemini key on the server only.
- Attendance photos and files are served only through authenticated or signed links.
- Make sure `app/ai_service.py` and `app/routers/ai_task.py` are committed; the app will not start without them.

## License

Add your license here, or state that the project is private.
