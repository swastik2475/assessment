-- PostgreSQL 16. Run with: psql -v ON_ERROR_STOP=1 -f applications.sql

-- 1. Schema
CREATE TABLE IF NOT EXISTS applications (
    application_id bigint      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    student_id     bigint      NOT NULL,
    job_id         bigint      NOT NULL,
    status         text        NOT NULL DEFAULT 'submitted'
                   CHECK (status IN ('submitted', 'under_review', 'accepted', 'rejected', 'withdrawn')),
    submitted_at   timestamptz NOT NULL DEFAULT now(),
    -- One application per student per job, enforced even under concurrency.
    CONSTRAINT applications_student_job_uq UNIQUE (student_id, job_id)
);

-- 2. Index for "latest applications for one job".
-- The equality column comes first, then the sort columns, so PostgreSQL reads
-- only the first 20 index entries and does not sort. The unique index above
-- starts with student_id, so it cannot do this efficiently.
-- Cost: extra storage and one more index write per insert.
-- On an existing busy table use CREATE INDEX CONCURRENTLY.
CREATE INDEX IF NOT EXISTS applications_job_latest_idx
    ON applications (job_id, submitted_at DESC, application_id DESC);

-- 3. Retry-safe insert.
-- $1 = student_id (from the authenticated session, never the request body), $2 = job_id.
-- A concurrent duplicate waits for the first transaction, then does nothing.
-- A retry never changes the original status or submitted_at.
PREPARE submit_application (bigint, bigint) AS
    INSERT INTO applications (student_id, job_id)
    VALUES ($1, $2)
    ON CONFLICT (student_id, job_id) DO NOTHING
    RETURNING application_id, status, submitted_at;

-- If submit_application returns no row, run this as a SEPARATE statement
-- (READ COMMITTED), so it can see the row committed by the other request.
PREPARE get_application (bigint, bigint) AS
    SELECT application_id, status, submitted_at
    FROM applications
    WHERE student_id = $1 AND job_id = $2;

-- API: row from insert -> 201 Created; row from select -> 200 OK with the same data.

-- 4. Latest 20 applications for one job
PREPARE latest_for_job (bigint) AS
    SELECT application_id, student_id, status, submitted_at
    FROM applications
    WHERE job_id = $1
    ORDER BY submitted_at DESC, application_id DESC
    LIMIT 20;

-- Demo (use a test database)
EXECUTE submit_application(1001, 7);  -- inserts
EXECUTE submit_application(1001, 7);  -- retry: no row
EXECUTE get_application(1001, 7);     -- returns the original
EXECUTE latest_for_job(7);

-- 5. Restore test (run monthly and before opening day)
--  a. Keep automated backups on (7+ days) so point-in-time recovery is possible.
--  b. Note a UTC time T, then run the checks below on the source for rows up to T.
--  c. Restore to T as a NEW private instance; never overwrite production:
--       aws rds restore-db-instance-to-point-in-time \
--         --source-db-instance-identifier <prod-id> \
--         --target-db-instance-identifier restore-test \
--         --restore-time <T> --no-publicly-accessible \
--         --db-subnet-group-name <db-subnets> --vpc-security-group-ids <restore-sg>
--     (UNTESTED; placeholders in <>)
--  d. Run the same checks on the restored copy, using the same T. Counts and
--     min/max must match (allow for status changes or deletes made after T).
--       SELECT count(*), min(submitted_at), max(submitted_at)
--         FROM applications WHERE submitted_at <= '<T>';
--       SELECT student_id, job_id FROM applications
--        GROUP BY 1, 2 HAVING count(*) > 1;               -- expect 0 rows
--       SELECT indexname FROM pg_indexes
--        WHERE tablename = 'applications';                -- expect 3 indexes
--  e. Confirm a duplicate insert is still rejected and latest_for_job works.
--  f. Record data loss (RPO) and time until usable (RTO), then delete the copy.
