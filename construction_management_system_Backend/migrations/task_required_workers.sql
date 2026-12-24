-- Additive migration; legacy tasks retain NULL and their existing assignments.
ALTER TABLE tasks ADD COLUMN IF NOT EXISTS required_workers INTEGER;
