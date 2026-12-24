-- Additive migration. Preserve every worker's legacy primary project and owner.
BEGIN;
ALTER TABLE public.workers ADD COLUMN IF NOT EXISTS owner_manager_id INTEGER REFERENCES public.managers(manager_id);
CREATE TABLE IF NOT EXISTS public.project_workers (
    project_id INTEGER NOT NULL REFERENCES public.projects(project_id) ON DELETE CASCADE,
    worker_id INTEGER NOT NULL REFERENCES public.workers(worker_id) ON DELETE CASCADE,
    PRIMARY KEY (project_id, worker_id)
);
ALTER TABLE public.project_workers ENABLE ROW LEVEL SECURITY;
CREATE INDEX IF NOT EXISTS ix_project_workers_worker_id ON public.project_workers(worker_id);
CREATE INDEX IF NOT EXISTS ix_workers_owner_manager_id ON public.workers(owner_manager_id);
UPDATE public.workers AS w SET owner_manager_id = p.manager_id
FROM public.projects AS p
WHERE w.owner_manager_id IS NULL AND w.project_id = p.project_id;
INSERT INTO public.project_workers (project_id, worker_id)
SELECT project_id, worker_id FROM public.workers WHERE project_id IS NOT NULL
ON CONFLICT (project_id, worker_id) DO NOTHING;
COMMIT;
