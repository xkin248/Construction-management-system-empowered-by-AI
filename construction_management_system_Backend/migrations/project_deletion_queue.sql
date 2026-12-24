-- Additive, idempotent project-object cleanup queue. No existing rows are changed.
-- RLS blocks access through Supabase's anonymous/authenticated data APIs; the
-- backend's database owner/service connection continues to manage this table.
BEGIN;
CREATE TABLE IF NOT EXISTS public.project_deletion_objects (
    id SERIAL PRIMARY KEY,
    object_key VARCHAR(1000) NOT NULL,
    bucket VARCHAR(200) NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ DEFAULT now(),
    CONSTRAINT uq_project_deletion_object UNIQUE (bucket, object_key)
);
ALTER TABLE public.project_deletion_objects ENABLE ROW LEVEL SECURITY;
COMMIT;
