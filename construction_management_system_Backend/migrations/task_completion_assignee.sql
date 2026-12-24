-- Apply to PostgreSQL/Supabase BEFORE deploying the corresponding backend.
-- Existing tasks retain their current behaviour until a manager designates
-- a worker. This migration does not modify task assignments or evidence.
BEGIN;
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS completion_assignee_worker_id INTEGER REFERENCES workers(worker_id);
COMMIT;
