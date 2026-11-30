-- ============================================================
-- QUERY PERFORMANCE MANAGEMENT AND BOTTLENECK ANALYSIS
-- PostgreSQL 14+
--
-- Models query telemetry, fingerprint aggregation, resource
-- monitoring, threshold evaluation, and optimization reporting.
--
-- Execute using a role authorized to create schemas and objects.
-- ============================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS performance;

SET search_path TO performance, public;

-- ------------------------------------------------------------
-- 1. PERFORMANCE POLICY
-- ------------------------------------------------------------

CREATE TABLE IF NOT EXISTS performance_policy (
    policy_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    policy_name VARCHAR(100) NOT NULL UNIQUE,

    slow_threshold_ms NUMERIC(12, 2) NOT NULL
        CHECK (slow_threshold_ms >= 0),

    critical_threshold_ms NUMERIC(12, 2) NOT NULL
        CHECK (critical_threshold_ms >= slow_threshold_ms),

    total_time_threshold_ms NUMERIC(16, 2) NOT NULL
        CHECK (total_time_threshold_ms >= 0),

    frequency_threshold INTEGER NOT NULL
        CHECK (frequency_threshold > 0),

    variance_threshold_ms NUMERIC(12, 2) NOT NULL
        CHECK (variance_threshold_ms >= 0),

    cpu_threshold_ms NUMERIC(16, 2) NOT NULL
        CHECK (cpu_threshold_ms >= 0),

    wait_threshold_ms NUMERIC(16, 2) NOT NULL
        CHECK (wait_threshold_ms >= 0),

    read_threshold BIGINT NOT NULL
        CHECK (read_threshold >= 0),

    result_threshold BIGINT NOT NULL
        CHECK (result_threshold >= 0),

    active BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

INSERT INTO performance_policy (
    policy_name,
    slow_threshold_ms,
    critical_threshold_ms,
    total_time_threshold_ms,
    frequency_threshold,
    variance_threshold_ms,
    cpu_threshold_ms,
    wait_threshold_ms,
    read_threshold,
    result_threshold
)
VALUES (
    'STANDARD',
    500,
    2000,
    10000,
    100,
    500,
    1000,
    500,
    100000,
    10000
)
ON CONFLICT (policy_name) DO NOTHING;

-- ------------------------------------------------------------
-- 2. DATABASE AND QUERY IDENTITIES
-- ------------------------------------------------------------

CREATE TABLE IF NOT EXISTS monitored_database (
    database_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    database_name VARCHAR(150) NOT NULL UNIQUE,
    environment VARCHAR(30) NOT NULL
        CHECK (
            environment IN (
                'DEVELOPMENT',
                'TEST',
                'STAGING',
                'PRODUCTION'
            )
        ),
    active BOOLEAN NOT NULL DEFAULT TRUE,
    registered_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS query_fingerprint (
    fingerprint_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    database_id BIGINT NOT NULL
        REFERENCES monitored_database(database_id),

    fingerprint VARCHAR(64) NOT NULL,
    normalized_sql TEXT NOT NULL,

    query_category VARCHAR(30) NOT NULL
        CHECK (
            query_category IN (
                'SELECT',
                'INSERT',
                'UPDATE',
                'DELETE',
                'DDL',
                'OTHER'
            )
        ),

    first_seen_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_seen_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    UNIQUE (database_id, fingerprint)
);

-- ------------------------------------------------------------
-- 3. QUERY EXECUTION TELEMETRY
-- ------------------------------------------------------------

CREATE TABLE IF NOT EXISTS query_execution (
    execution_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    fingerprint_id BIGINT NOT NULL
        REFERENCES query_fingerprint(fingerprint_id),

    execution_reference UUID NOT NULL UNIQUE
        DEFAULT gen_random_uuid(),

    executed_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    duration_ms NUMERIC(14, 3) NOT NULL
        CHECK (duration_ms >= 0),

    cpu_ms NUMERIC(14, 3) NOT NULL DEFAULT 0
        CHECK (cpu_ms >= 0),

    wait_ms NUMERIC(14, 3) NOT NULL DEFAULT 0
        CHECK (wait_ms >= 0),

    rows_returned BIGINT NOT NULL DEFAULT 0
        CHECK (rows_returned >= 0),

    logical_reads BIGINT NOT NULL DEFAULT 0
        CHECK (logical_reads >= 0),

    physical_reads BIGINT NOT NULL DEFAULT 0
        CHECK (physical_reads >= 0),

    execution_status VARCHAR(20) NOT NULL DEFAULT 'SUCCESS'
        CHECK (
            execution_status IN (
                'SUCCESS',
                'ERROR',
                'TIMEOUT',
                'CANCELLED'
            )
        ),

    error_code VARCHAR(100),
    application_name VARCHAR(150),
    query_tag VARCHAR(100),

    CHECK (
        execution_status = 'SUCCESS'
        OR error_code IS NOT NULL
    )
);

-- ------------------------------------------------------------
-- 4. EXECUTION PLAN HISTORY
-- ------------------------------------------------------------

CREATE TABLE IF NOT EXISTS execution_plan (
    plan_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    fingerprint_id BIGINT NOT NULL
        REFERENCES query_fingerprint(fingerprint_id),

    plan_hash VARCHAR(64) NOT NULL,

    plan_type VARCHAR(40) NOT NULL
        CHECK (
            plan_type IN (
                'SEQUENTIAL_SCAN',
                'INDEX_SCAN',
                'BITMAP_SCAN',
                'NESTED_LOOP',
                'HASH_JOIN',
                'MERGE_JOIN',
                'OTHER'
            )
        ),

    estimated_cost NUMERIC(18, 4)
        CHECK (estimated_cost IS NULL OR estimated_cost >= 0),

    estimated_rows BIGINT
        CHECK (estimated_rows IS NULL OR estimated_rows >= 0),

    actual_rows BIGINT
        CHECK (actual_rows IS NULL OR actual_rows >= 0),

    plan_document JSONB NOT NULL DEFAULT '{}'::JSONB,

    captured_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    UNIQUE (fingerprint_id, plan_hash)
);

-- ------------------------------------------------------------
-- 5. BOTTLENECK CLASSIFICATION
-- ------------------------------------------------------------

CREATE TABLE IF NOT EXISTS bottleneck_assessment (
    assessment_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    fingerprint_id BIGINT NOT NULL
        REFERENCES query_fingerprint(fingerprint_id),

    policy_id BIGINT NOT NULL
        REFERENCES performance_policy(policy_id),

    assessment_time TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    execution_count BIGINT NOT NULL CHECK (execution_count >= 0),

    total_time_ms NUMERIC(18, 3) NOT NULL
        CHECK (total_time_ms >= 0),

    average_time_ms NUMERIC(14, 3) NOT NULL
        CHECK (average_time_ms >= 0),

    p95_time_ms NUMERIC(14, 3) NOT NULL
        CHECK (p95_time_ms >= 0),

    maximum_time_ms NUMERIC(14, 3) NOT NULL
        CHECK (maximum_time_ms >= 0),

    severity VARCHAR(20) NOT NULL
        CHECK (
            severity IN (
                'LOW',
                'MEDIUM',
                'HIGH',
                'CRITICAL'
            )
        ),

    bottlenecks TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],

    recommendations TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[]
);

-- ------------------------------------------------------------
-- 6. INDEXES
-- ------------------------------------------------------------

CREATE INDEX IF NOT EXISTS idx_execution_fingerprint_time
ON query_execution (
    fingerprint_id,
    executed_at DESC
);

CREATE INDEX IF NOT EXISTS idx_execution_duration
ON query_execution (
    duration_ms DESC
)
WHERE duration_ms >= 500;

CREATE INDEX IF NOT EXISTS idx_execution_status_time
ON query_execution (
    execution_status,
    executed_at DESC
);

CREATE INDEX IF NOT EXISTS idx_execution_query_tag
ON query_execution (query_tag)
WHERE query_tag IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_assessment_severity_time
ON bottleneck_assessment (
    severity,
    assessment_time DESC
);

CREATE INDEX IF NOT EXISTS idx_plan_fingerprint_time
ON execution_plan (
    fingerprint_id,
    captured_at DESC
);

CREATE INDEX IF NOT EXISTS idx_plan_document
ON execution_plan USING GIN (plan_document);

-- ------------------------------------------------------------
-- 7. QUERY CATALOG
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW query_performance_catalog AS
SELECT
    qf.fingerprint_id,
    md.database_name,
    md.environment,
    qf.fingerprint,
    qf.normalized_sql,
    qf.query_category,
    qf.first_seen_at,
    qf.last_seen_at,

    COUNT(qe.execution_id) AS executions,

    COALESCE(
        ROUND(SUM(qe.duration_ms), 2),
        0
    ) AS total_time_ms,

    COALESCE(
        ROUND(AVG(qe.duration_ms), 2),
        0
    ) AS average_time_ms,

    COALESCE(
        ROUND(
            (
                PERCENTILE_CONT(0.95)
                WITHIN GROUP (
                    ORDER BY qe.duration_ms
                )
            )::NUMERIC,
            2
        ),
        0
    ) AS p95_time_ms,

    COALESCE(MAX(qe.duration_ms), 0) AS maximum_time_ms,

    COALESCE(SUM(qe.cpu_ms), 0) AS total_cpu_ms,

    COALESCE(SUM(qe.wait_ms), 0) AS total_wait_ms,

    COALESCE(SUM(qe.logical_reads), 0) AS logical_reads,

    COALESCE(SUM(qe.physical_reads), 0) AS physical_reads,

    COALESCE(SUM(qe.rows_returned), 0) AS total_rows,

    COUNT(*) FILTER (
        WHERE qe.execution_status <> 'SUCCESS'
    ) AS failed_executions

FROM query_fingerprint qf

JOIN monitored_database md
    ON md.database_id = qf.database_id

LEFT JOIN query_execution qe
    ON qe.fingerprint_id = qf.fingerprint_id

GROUP BY
    qf.fingerprint_id,
    md.database_name,
    md.environment,
    qf.fingerprint,
    qf.normalized_sql,
    qf.query_category,
    qf.first_seen_at,
    qf.last_seen_at;

-- ------------------------------------------------------------
-- 8. REGISTER QUERY FINGERPRINT
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION register_query(
    p_database_name VARCHAR,
    p_fingerprint VARCHAR,
    p_normalized_sql TEXT,
    p_query_category VARCHAR
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_database_id BIGINT;
    v_fingerprint_id BIGINT;
BEGIN
    IF NULLIF(TRIM(p_database_name), '') IS NULL
       OR NULLIF(TRIM(p_fingerprint), '') IS NULL
       OR NULLIF(TRIM(p_normalized_sql), '') IS NULL
    THEN
        RAISE EXCEPTION 'Query registration fields are required';
    END IF;

    IF p_query_category NOT IN (
        'SELECT', 'INSERT', 'UPDATE', 'DELETE', 'DDL', 'OTHER'
    ) THEN
        RAISE EXCEPTION 'Unsupported query category';
    END IF;

    SELECT database_id
    INTO v_database_id
    FROM monitored_database
    WHERE database_name = p_database_name
      AND active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Database is not registered or inactive';
    END IF;

    INSERT INTO query_fingerprint (
        database_id,
        fingerprint,
        normalized_sql,
        query_category
    )
    VALUES (
        v_database_id,
        p_fingerprint,
        p_normalized_sql,
        p_query_category
    )
    ON CONFLICT (database_id, fingerprint)
    DO UPDATE SET
        last_seen_at = CURRENT_TIMESTAMP,
        normalized_sql = EXCLUDED.normalized_sql
    RETURNING fingerprint_id INTO v_fingerprint_id;

    RETURN v_fingerprint_id;
END;
$$;

-- ------------------------------------------------------------
-- 9. RECORD EXECUTION
-- ------------------------------------------------------------

CREATE OR REPLACE PROCEDURE record_query_execution(
    p_fingerprint_id BIGINT,
    p_duration_ms NUMERIC,
    p_cpu_ms NUMERIC DEFAULT 0,
    p_wait_ms NUMERIC DEFAULT 0,
    p_rows_returned BIGINT DEFAULT 0,
    p_logical_reads BIGINT DEFAULT 0,
    p_physical_reads BIGINT DEFAULT 0,
    p_status VARCHAR DEFAULT 'SUCCESS',
    p_error_code VARCHAR DEFAULT NULL,
    p_application_name VARCHAR DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_duration_ms < 0
       OR p_cpu_ms < 0
       OR p_wait_ms < 0
       OR p_rows_returned < 0
       OR p_logical_reads < 0
       OR p_physical_reads < 0
    THEN
        RAISE EXCEPTION 'Execution metrics cannot be negative';
    END IF;

    IF p_status NOT IN (
        'SUCCESS', 'ERROR', 'TIMEOUT', 'CANCELLED'
    ) THEN
        RAISE EXCEPTION 'Invalid execution status';
    END IF;

    IF p_status <> 'SUCCESS' AND p_error_code IS NULL THEN
        RAISE EXCEPTION 'Failed execution requires an error code';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM query_fingerprint
        WHERE fingerprint_id = p_fingerprint_id
    ) THEN
        RAISE EXCEPTION 'Unknown query fingerprint';
    END IF;

    INSERT INTO query_execution (
        fingerprint_id,
        duration_ms,
        cpu_ms,
        wait_ms,
        rows_returned,
        logical_reads,
        physical_reads,
        execution_status,
        error_code,
        application_name
    )
    VALUES (
        p_fingerprint_id,
        p_duration_ms,
        p_cpu_ms,
        p_wait_ms,
        p_rows_returned,
        p_logical_reads,
        p_physical_reads,
        p_status,
        p_error_code,
        p_application_name
    );
END;
$$;

-- ------------------------------------------------------------
-- 10. EVALUATE QUERY PERFORMANCE
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION evaluate_query(
    p_fingerprint_id BIGINT,
    p_policy_name VARCHAR DEFAULT 'STANDARD'
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_policy performance_policy%ROWTYPE;

    v_count BIGINT;
    v_total NUMERIC;
    v_average NUMERIC;
    v_p95 NUMERIC;
    v_maximum NUMERIC;

    v_cpu NUMERIC;
    v_wait NUMERIC;
    v_reads BIGINT;
    v_rows BIGINT;
    v_errors BIGINT;

    v_severity VARCHAR(20) := 'LOW';

    v_bottlenecks TEXT[] := ARRAY[]::TEXT[];
    v_recommendations TEXT[] := ARRAY[]::TEXT[];

    v_assessment_id BIGINT;
BEGIN
    SELECT *
    INTO v_policy
    FROM performance_policy
    WHERE policy_name = p_policy_name
      AND active = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Active policy not found';
    END IF;

    SELECT
        COUNT(*),
        COALESCE(SUM(duration_ms), 0),
        COALESCE(AVG(duration_ms), 0),
        COALESCE(
            PERCENTILE_CONT(0.95)
            WITHIN GROUP (ORDER BY duration_ms),
            0
        ),
        COALESCE(MAX(duration_ms), 0),
        COALESCE(SUM(cpu_ms), 0),
        COALESCE(SUM(wait_ms), 0),
        COALESCE(SUM(logical_reads), 0),
        COALESCE(SUM(rows_returned), 0),
        COUNT(*) FILTER (
            WHERE execution_status <> 'SUCCESS'
        )
    INTO
        v_count,
        v_total,
        v_average,
        v_p95,
        v_maximum,
        v_cpu,
        v_wait,
        v_reads,
        v_rows,
        v_errors
    FROM query_execution
    WHERE fingerprint_id = p_fingerprint_id;

    IF v_count = 0 THEN
        RAISE EXCEPTION 'No execution data exists for query';
    END IF;

    IF v_maximum >= v_policy.slow_threshold_ms THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'SLOW_EXECUTION'
        );
    END IF;

    IF v_count >= v_policy.frequency_threshold THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'HIGH_FREQUENCY'
        );
        v_recommendations := array_append(
            v_recommendations,
            'Evaluate application caching and batching'
        );
    END IF;

    IF v_total >= v_policy.total_time_threshold_ms THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'HIGH_TOTAL_TIME'
        );
    END IF;

    IF v_cpu >= v_policy.cpu_threshold_ms THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'HIGH_CPU'
        );
        v_recommendations := array_append(
            v_recommendations,
            'Investigate CPU-intensive expressions and execution plans'
        );
    END IF;

    IF v_wait >= v_policy.wait_threshold_ms THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'HIGH_WAIT'
        );
        v_recommendations := array_append(
            v_recommendations,
            'Inspect lock contention and database wait events'
        );
    END IF;

    IF v_reads >= v_policy.read_threshold THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'HIGH_READS'
        );
        v_recommendations := array_append(
            v_recommendations,
            'Investigate table scans and buffer reads'
        );
    END IF;

    IF v_rows / v_count >= v_policy.result_threshold THEN
        v_bottlenecks := array_append(
            v_bottlenecks,
            'LARGE_RESULT_SET'
        );
        v_recommendations := array_append(
            v_recommendations,
            'Reduce result transfer using filtering and pagination'
        );
    END IF;

    IF v_maximum >= v_policy.critical_threshold_ms THEN
        v_severity := 'CRITICAL';
    ELSIF (
        v_maximum >= v_policy.slow_threshold_ms
        OR v_total >= v_policy.total_time_threshold_ms
    ) THEN
        v_severity := 'HIGH';
    ELSIF cardinality(v_bottlenecks) > 0 THEN
        v_severity := 'MEDIUM';
    END IF;

    IF cardinality(v_recommendations) = 0 THEN
        v_recommendations := ARRAY[
            'Continue monitoring query performance'
        ];
    END IF;

    INSERT INTO bottleneck_assessment (
        fingerprint_id,
        policy_id,
        execution_count,
        total_time_ms,
        average_time_ms,
        p95_time_ms,
        maximum_time_ms,
        severity,
        bottlenecks,
        recommendations
    )
    VALUES (
        p_fingerprint_id,
        v_policy.policy_id,
        v_count,
        v_total,
        v_average,
        v_p95,
        v_maximum,
        v_severity,
        v_bottlenecks,
        v_recommendations
    )
    RETURNING assessment_id INTO v_assessment_id;

    RETURN v_assessment_id;
END;
$$;

-- ------------------------------------------------------------
-- 11. SLOW QUERY REPORT
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW slow_query_report AS
SELECT
    catalog.database_name,
    catalog.environment,
    catalog.fingerprint,
    catalog.normalized_sql,
    catalog.executions,
    catalog.total_time_ms,
    catalog.average_time_ms,
    catalog.p95_time_ms,
    catalog.maximum_time_ms,
    catalog.failed_executions
FROM query_performance_catalog catalog
JOIN performance_policy policy
    ON policy.policy_name = 'STANDARD'
   AND policy.active = TRUE
WHERE catalog.maximum_time_ms >= policy.slow_threshold_ms;

-- ------------------------------------------------------------
-- 12. RESOURCE BOTTLENECK REPORT
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW resource_bottleneck_report AS
SELECT
    catalog.database_name,
    catalog.fingerprint,
    catalog.executions,
    catalog.total_cpu_ms,
    catalog.total_wait_ms,
    catalog.logical_reads,
    catalog.physical_reads,
    CASE
        WHEN catalog.total_wait_ms > catalog.total_cpu_ms
            THEN 'WAIT_DOMINATED'
        WHEN catalog.total_cpu_ms > catalog.total_wait_ms
            THEN 'CPU_DOMINATED'
        ELSE 'BALANCED'
    END AS resource_profile
FROM query_performance_catalog catalog;

-- ------------------------------------------------------------
-- 13. DEMONSTRATION DATABASE AND QUERIES
-- ------------------------------------------------------------

INSERT INTO monitored_database (
    database_name,
    environment
)
VALUES
    ('orders_production', 'PRODUCTION'),
    ('analytics_staging', 'STAGING')
ON CONFLICT (database_name) DO NOTHING;

DO $$
DECLARE
    v_customer BIGINT;
    v_aggregation BIGINT;
    v_report BIGINT;
BEGIN
    v_customer := register_query(
        'orders_production',
        'fp_customer_lookup',
        'SELECT * FROM orders WHERE customer_id = ?',
        'SELECT'
    );

    v_aggregation := register_query(
        'orders_production',
        'fp_order_aggregation',
        'SELECT SUM(amount) FROM orders GROUP BY status',
        'SELECT'
    );

    v_report := register_query(
        'orders_production',
        'fp_order_report',
        'SELECT * FROM orders ORDER BY created_at',
        'SELECT'
    );

    -- Customer query executions.
    CALL record_query_execution(
        v_customer, 650, 300, 100,
        100, 15000, 500, 'SUCCESS'
    );

    CALL record_query_execution(
        v_customer, 240, 120, 20,
        100, 8000, 100, 'SUCCESS'
    );

    CALL record_query_execution(
        v_customer, 120, 70, 10,
        100, 5000, 50, 'SUCCESS'
    );

    -- Aggregation query executions.
    CALL record_query_execution(
        v_aggregation, 2100, 1500, 400,
        1000, 120000, 20000, 'SUCCESS'
    );

    CALL record_query_execution(
        v_aggregation, 1700, 1200, 300,
        1000, 110000, 18000, 'SUCCESS'
    );

    -- Report query with a timeout.
    CALL record_query_execution(
        v_report, 2600, 1700, 600,
        25000, 250000, 50000,
        'TIMEOUT',
        'STATEMENT_TIMEOUT'
    );

    -- Capture sample execution plans.
    INSERT INTO execution_plan (
        fingerprint_id,
        plan_hash,
        plan_type,
        estimated_cost,
        estimated_rows,
        actual_rows,
        plan_document
    )
    VALUES
    (
        v_customer,
        'plan_customer_001',
        'INDEX_SCAN',
        25.5,
        100,
        100,
        '{"node": "Index Scan", "index": "idx_orders_customer"}'
    ),
    (
        v_aggregation,
        'plan_aggregation_001',
        'SEQUENTIAL_SCAN',
        5000,
        1000,
        1000,
        '{"node": "Seq Scan", "reason": "Large aggregation input"}'
    ),
    (
        v_report,
        'plan_report_001',
        'SEQUENTIAL_SCAN',
        9000,
        25000,
        25000,
        '{"node": "Seq Scan", "sort": "created_at"}'
    );

    -- Evaluate all registered query fingerprints.
    PERFORM evaluate_query(v_customer);
    PERFORM evaluate_query(v_aggregation);
    PERFORM evaluate_query(v_report);
END;
$$;

-- ------------------------------------------------------------
-- 14. RETRIEVAL: QUERY PERFORMANCE
-- ------------------------------------------------------------

SELECT
    database_name,
    fingerprint,
    executions,
    average_time_ms,
    p95_time_ms,
    maximum_time_ms,
    total_time_ms
FROM query_performance_catalog
ORDER BY total_time_ms DESC;

-- ------------------------------------------------------------
-- 15. RETRIEVAL: SLOW EXECUTIONS
-- ------------------------------------------------------------

SELECT
    qe.execution_id,
    qf.fingerprint,
    qe.duration_ms,
    qe.cpu_ms,
    qe.wait_ms,
    qe.execution_status,
    qe.error_code,
    qe.executed_at
FROM query_execution qe
JOIN query_fingerprint qf
    ON qf.fingerprint_id = qe.fingerprint_id
WHERE qe.duration_ms >= 500
ORDER BY qe.duration_ms DESC;

-- ------------------------------------------------------------
-- 16. VALIDATION: INVALID METRICS
-- ------------------------------------------------------------

DO $$
DECLARE
    v_fingerprint BIGINT;
BEGIN
    SELECT fingerprint_id
    INTO v_fingerprint
    FROM query_fingerprint
    WHERE fingerprint = 'fp_customer_lookup';

    BEGIN
        CALL record_query_execution(
            v_fingerprint,
            -10,
            0,
            0,
            0,
            0,
            0
        );
    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE 'Invalid duration rejected: %', SQLERRM;
    END;
END;
$$;

-- ------------------------------------------------------------
-- 17. AGGREGATION: MOST EXPENSIVE QUERY GROUPS
-- ------------------------------------------------------------

WITH query_cost AS (
    SELECT
        fingerprint_id,
        COUNT(*) AS executions,
        SUM(duration_ms) AS total_time,
        AVG(duration_ms) AS average_time,
        MAX(duration_ms) AS maximum_time,
        SUM(cpu_ms) AS total_cpu
    FROM query_execution
    GROUP BY fingerprint_id
),
ranked_queries AS (
    SELECT
        qf.fingerprint,
        qc.*,
        DENSE_RANK() OVER (
            ORDER BY qc.total_time DESC
        ) AS cost_rank
    FROM query_cost qc
    JOIN query_fingerprint qf
        ON qf.fingerprint_id = qc.fingerprint_id
)
SELECT *
FROM ranked_queries
ORDER BY cost_rank;

-- ------------------------------------------------------------
-- 18. EVALUATION: RESOURCE DISTRIBUTION
-- ------------------------------------------------------------

SELECT
    qf.fingerprint,
    SUM(qe.cpu_ms) AS cpu_time_ms,
    SUM(qe.wait_ms) AS wait_time_ms,
    SUM(qe.duration_ms) AS elapsed_time_ms,
    CASE
        WHEN SUM(qe.wait_ms) > SUM(qe.cpu_ms)
            THEN 'WAIT_DOMINATED'
        WHEN SUM(qe.cpu_ms) > SUM(qe.wait_ms)
            THEN 'CPU_DOMINATED'
        ELSE 'BALANCED'
    END AS bottleneck_type
FROM query_execution qe
JOIN query_fingerprint qf
    ON qf.fingerprint_id = qe.fingerprint_id
GROUP BY qf.fingerprint
ORDER BY elapsed_time_ms DESC;

-- ------------------------------------------------------------
-- 19. REPORTING: LATEST ASSESSMENTS
-- ------------------------------------------------------------

SELECT
    qf.fingerprint,
    ba.assessment_time,
    ba.execution_count,
    ba.average_time_ms,
    ba.p95_time_ms,
    ba.maximum_time_ms,
    ba.severity,
    ba.bottlenecks,
    ba.recommendations
FROM bottleneck_assessment ba
JOIN query_fingerprint qf
    ON qf.fingerprint_id = ba.fingerprint_id
ORDER BY
    ba.assessment_time DESC,
    ba.maximum_time_ms DESC;

-- ------------------------------------------------------------
-- 20. WORKFLOW: REASSESS QUERIES
-- ------------------------------------------------------------

DO $$
DECLARE
    query_record RECORD;
BEGIN
    FOR query_record IN
        SELECT fingerprint_id
        FROM query_fingerprint
    LOOP
        PERFORM evaluate_query(
            query_record.fingerprint_id,
            'STANDARD'
        );
    END LOOP;
END;
$$;

-- ------------------------------------------------------------
-- 21. EXECUTION PLAN COMPARISON
-- ------------------------------------------------------------

SELECT
    qf.fingerprint,
    ep.plan_hash,
    ep.plan_type,
    ep.estimated_cost,
    ep.estimated_rows,
    ep.actual_rows,
    ep.captured_at,
    ep.plan_document
FROM execution_plan ep
JOIN query_fingerprint qf
    ON qf.fingerprint_id = ep.fingerprint_id
ORDER BY
    qf.fingerprint,
    ep.captured_at DESC;

-- ------------------------------------------------------------
-- 22. GOVERNANCE: ACTIVE POLICY
-- ------------------------------------------------------------

SELECT
    policy_name,
    slow_threshold_ms,
    critical_threshold_ms,
    total_time_threshold_ms,
    frequency_threshold,
    variance_threshold_ms,
    active
FROM performance_policy
WHERE active = TRUE;

COMMIT;

-- ============================================================
-- PRODUCTION NOTES
--
-- 1. PostgreSQL execution-plan inspection:
--    EXPLAIN (ANALYZE, BUFFERS, SETTINGS) SELECT ...
--
-- 2. EXPLAIN ANALYZE executes the statement. Use caution with
--    statements that modify production data.
--
-- 3. pg_stat_statements can provide cumulative query statistics
--    when installed and configured by a database administrator.
--
-- 4. Duration alone does not identify the root cause. Correlate
--    CPU, waits, reads, plans, locks, and data distribution.
--
-- 5. Telemetry retention, access controls, partitioning, and
--    execution-plan storage require production-specific policies.
--
-- 6. Never store credentials or sensitive parameter values in
--    SQL telemetry or execution-plan metadata.
-- ============================================================
