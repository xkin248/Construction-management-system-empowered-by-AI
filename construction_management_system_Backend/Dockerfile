# ── Stage 1: Builder (has gcc + libpq-dev for compiling psycopg2) ──────────────
FROM python:3.11-slim AS builder

RUN apt-get update && apt-get install -y --no-install-recommends \
    gcc \
    libpq-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
# Install into /install so we can copy just the packages to the runtime image
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt


# ── Stage 2: Runtime (no compiler, ~75% smaller image) ─────────────────────────
FROM python:3.11-slim

# Only the runtime shared library is needed (not the dev headers / gcc)
RUN apt-get update && apt-get install -y --no-install-recommends \
    libpq5 \
    && rm -rf /var/lib/apt/lists/*

# Copy installed packages from builder
COPY --from=builder /install /usr/local

WORKDIR /app
COPY . .

EXPOSE 8000

# Single worker on purpose — do not raise this without moving shared state first.
# The rate-limit counters in app/rate_limit.py live in process memory, and the
# background scheduler starts its own thread inside every worker process. With
# more than one worker each process keeps a separate copy of the counters, so
# every configured limit is effectively multiplied by the number of workers.
# Keep --workers 1 until that state has been migrated to shared storage (DB or
# Redis); app.rate_limit warns at import time if a multi-worker start is detected.
CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000} --workers 1"]
