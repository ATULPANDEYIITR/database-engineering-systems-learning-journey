-- ============================================================
-- PERFORMANCE TESTING, BENCHMARKING AND WORKLOAD GENERATION
-- PostgreSQL 15+
--
-- Provides:
--   Benchmark run management
--   Workload definitions
--   Workload distribution configuration
--   Concurrent worker tracking
--   Individual performance measurements
--   Latency and throughput aggregation
--   SLO evaluation
--   Regression comparison
--   Transaction-safe state transitions
--   Audit history
-- ============================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS performance_lab;

SET search_path TO performance_lab, public;

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- ------------------------------------------------------------
-- Enumerated domain types
-- ------------------------------------------------------------

CREATE TYPE workload_type AS ENUM (
    'uniform',
    'read_heavy',
    'write_heavy',
    'burst',
    'mixed',
    'custom'
);

CREATE TYPE run_status AS ENUM (
    'created',
    'queued',
    'warming_up',
    'running',
    'completed',
    'failed',
    'cancelled'
);

CREATE TYPE workload_operation AS ENUM (
    'read',
    'insert',
    'update',
    'delete',
    'http_get',
    'http_post'
);

CREATE TYPE measurement_type AS ENUM (
    'latency',
    'throughput',
    'error_rate',
    'cpu',
    'memory',
    'network'
);

-- ------------------------------------------------------------
-- Users and ownership
-- ------------------------------------------------------------

CREATE TABLE benchmark_users (
    user_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    username VARCHAR(100) NOT NULL UNIQUE,
    email VARCHAR(254) NOT NULL UNIQUE,
    is_active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT valid_username
        CHECK (username ~ '^[A-Za-z0-9_.-]{3,100}$')
);

CREATE TABLE projects (
    project_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    project_name VARCHAR(150) NOT NULL,
    owner_id BIGINT NOT NULL REFERENCES benchmark_users(user_id),
    description TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    UNIQUE (owner_id, project_name)
);

-- ------------------------------------------------------------
-- Workload definitions
-- ------------------------------------------------------------

CREATE TABLE workload_profiles (
    workload_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    project_id BIGINT NOT NULL REFERENCES projects(project_id),
    workload_name VARCHAR(150) NOT NULL,
    workload_description TEXT,

    distribution workload_type NOT NULL,

    target_rps NUMERIC(14, 3) NOT NULL DEFAULT 10,
    concurrency INTEGER NOT NULL DEFAULT 10,
    duration_seconds INTEGER NOT NULL DEFAULT 60,
    warmup_seconds INTEGER NOT NULL DEFAULT 10,

    read_percentage NUMERIC(5, 2) NOT NULL DEFAULT 80,
    write_percentage NUMERIC(5, 2) NOT NULL DEFAULT 20,

    random_seed BIGINT NOT NULL DEFAULT 42,
    maximum_requests BIGINT NOT NULL DEFAULT 100000,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT valid_target_rps
        CHECK (target_rps > 0),

    CONSTRAINT valid_concurrency
        CHECK (concurrency BETWEEN 1 AND 10000),

    CONSTRAINT valid_duration
        CHECK (duration_seconds BETWEEN 1 AND 86400),

    CONSTRAINT valid_warmup
        CHECK (warmup_seconds BETWEEN 0 AND 3600),

    CONSTRAINT valid_percentages
        CHECK (
            read_percentage >= 0
            AND write_percentage >= 0
            AND read_percentage + write_percentage = 100
        ),

    CONSTRAINT valid_maximum_requests
        CHECK (maximum_requests BETWEEN 1 AND 100000000),

    UNIQUE (project_id, workload_name)
);

-- ------------------------------------------------------------
-- Benchmark environments
-- ------------------------------------------------------------

CREATE TABLE benchmark_environments (
    environment_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    project_id BIGINT NOT NULL REFERENCES projects(project_id),
    environment_name VARCHAR(100) NOT NULL,
    application_version VARCHAR(100) NOT NULL,
    environment_type VARCHAR(50) NOT NULL,
    cpu_cores NUMERIC(8, 2),
    memory_mb BIGINT,
    operating_system VARCHAR(150),
    database_version VARCHAR(100),
    configuration JSONB NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CHECK (cpu_cores IS NULL OR cpu_cores > 0),
    CHECK (memory_mb IS NULL OR memory_mb > 0),

    UNIQUE (project_id, environment_name, application_version)
);

-- ------------------------------------------------------------
-- Benchmark executions
-- ------------------------------------------------------------

CREATE TABLE benchmark_runs (
    run_id UUID PRIMARY KEY DEFAULT gen_random_uuid(),

    workload_id BIGINT NOT NULL
        REFERENCES workload_profiles(workload_id),

    environment_id BIGINT NOT NULL
        REFERENCES benchmark_environments(environment_id),

    executed_by BIGINT NOT NULL
        REFERENCES benchmark_users(user_id),

    status run_status NOT NULL DEFAULT 'created',

    started_at TIMESTAMPTZ,
    completed_at TIMESTAMPTZ,

    actual_duration_seconds NUMERIC(14, 3),

    total_requests BIGINT NOT NULL DEFAULT 0,
    successful_requests BIGINT NOT NULL DEFAULT 0,
    failed_requests BIGINT NOT NULL DEFAULT 0,

    achieved_rps NUMERIC(14, 3),

    error_message TEXT,

    metadata JSONB NOT NULL DEFAULT '{}',

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT valid_request_counts
        CHECK (
            total_requests >= 0
            AND successful_requests >= 0
            AND failed_requests >= 0
            AND total_requests =
                successful_requests + failed_requests
        ),

    CONSTRAINT valid_duration_value
        CHECK (
            actual_duration_seconds IS NULL
            OR actual_duration_seconds > 0
        ),

    CONSTRAINT valid_throughput
        CHECK (achieved_rps IS NULL OR achieved_rps >= 0),

    CONSTRAINT valid_timestamps
        CHECK (
            completed_at IS NULL
            OR started_at IS NULL
            OR completed_at >= started_at
        )
);

-- ------------------------------------------------------------
-- Benchmark workers
-- ------------------------------------------------------------

CREATE TABLE benchmark_workers (
    worker_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    run_id UUID NOT NULL REFERENCES benchmark_runs(run_id)
        ON DELETE CASCADE,

    worker_number INTEGER NOT NULL,
    worker_status VARCHAR(20) NOT NULL DEFAULT 'created',

    assigned_requests BIGINT NOT NULL DEFAULT 0,
    completed_requests BIGINT NOT NULL DEFAULT 0,

    started_at TIMESTAMPTZ,
    completed_at TIMESTAMPTZ,

    CHECK (worker_number >= 0),
    CHECK (assigned_requests >= 0),
    CHECK (completed_requests >= 0),
    CHECK (completed_requests <= assigned_requests),

    UNIQUE (run_id, worker_number)
);

-- ------------------------------------------------------------
-- Individual measurements
-- ------------------------------------------------------------

CREATE TABLE performance_measurements (
    measurement_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    run_id UUID NOT NULL REFERENCES benchmark_runs(run_id)
        ON DELETE CASCADE,

    worker_id BIGINT REFERENCES benchmark_workers(worker_id),

    operation workload_operation NOT NULL,

    latency_ms NUMERIC(16, 6) NOT NULL,

    status_code INTEGER,

    successful BOOLEAN NOT NULL,

    response_bytes BIGINT NOT NULL DEFAULT 0,

    error_category VARCHAR(100),

    measured_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CHECK (latency_ms >= 0),
    CHECK (response_bytes >= 0),
    CHECK (status_code IS NULL OR status_code BETWEEN 100 AND 599)
);

-- ------------------------------------------------------------
-- System resource measurements
-- ------------------------------------------------------------

CREATE TABLE resource_measurements (
    resource_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    run_id UUID NOT NULL REFERENCES benchmark_runs(run_id)
        ON DELETE CASCADE,

    measurement_kind measurement_type NOT NULL,

    metric_value NUMERIC(18, 6) NOT NULL,

    unit VARCHAR(30) NOT NULL,

    measured_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CHECK (metric_value >= 0)
);

-- ------------------------------------------------------------
-- Service-level objectives
-- ------------------------------------------------------------

CREATE TABLE performance_slos (
    slo_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    project_id BIGINT NOT NULL REFERENCES projects(project_id),

    slo_name VARCHAR(150) NOT NULL,

    maximum_p95_latency_ms NUMERIC(14, 3),

    maximum_p99_latency_ms NUMERIC(14, 3),

    minimum_throughput_rps NUMERIC(14, 3),

    maximum_error_rate NUMERIC(8, 5),

    maximum_cpu_percent NUMERIC(6, 3),

    maximum_memory_mb BIGINT,

    enabled BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CHECK (
        maximum_p95_latency_ms IS NULL
        OR maximum_p95_latency_ms > 0
    ),

    CHECK (
        maximum_p99_latency_ms IS NULL
        OR maximum_p99_latency_ms > 0
    ),

    CHECK (
        minimum_throughput_rps IS NULL
        OR minimum_throughput_rps >= 0
    ),

    CHECK (
        maximum_error_rate IS NULL
        OR maximum_error_rate BETWEEN 0 AND 1
    ),

    CHECK (
        maximum_cpu_percent IS NULL
        OR maximum_cpu_percent BETWEEN 0 AND 100
    ),

    CHECK (
        maximum_memory_mb IS NULL
        OR maximum_memory_mb > 0
    )
);

-- ------------------------------------------------------------
-- SLO evaluation history
-- ------------------------------------------------------------

CREATE TABLE slo_evaluations (
    evaluation_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    run_id UUID NOT NULL REFERENCES benchmark_runs(run_id)
        ON DELETE CASCADE,

    slo_id BIGINT NOT NULL REFERENCES performance_slos(slo_id),

    passed BOOLEAN NOT NULL,

    observed_metrics JSONB NOT NULL,

    violations JSONB NOT NULL DEFAULT '[]',

    evaluated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    UNIQUE (run_id, slo_id)
);

-- ------------------------------------------------------------
-- Benchmark audit trail
-- ------------------------------------------------------------

CREATE TABLE benchmark_audit (
    audit_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    run_id UUID NOT NULL REFERENCES benchmark_runs(run_id)
        ON DELETE CASCADE,

    previous_status run_status,
    new_status run_status NOT NULL,

    changed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    details JSONB NOT NULL DEFAULT '{}'
);

-- ------------------------------------------------------------
-- Indexes
-- ------------------------------------------------------------

CREATE INDEX idx_runs_project_time
ON benchmark_runs(environment_id, created_at DESC);

CREATE INDEX idx_runs_status
ON benchmark_runs(status, created_at DESC);

CREATE INDEX idx_runs_workload
ON benchmark_runs(workload_id, created_at DESC);

CREATE INDEX idx_measurements_run_time
ON performance_measurements(run_id, measured_at);

CREATE INDEX idx_measurements_run_latency
ON performance_measurements(run_id, latency_ms);

CREATE INDEX idx_measurements_failed
ON performance_measurements(run_id, measured_at)
WHERE successful = FALSE;

CREATE INDEX idx_workers_run
ON benchmark_workers(run_id, worker_status);

CREATE INDEX idx_resource_run_type
ON resource_measurements(run_id, measurement_kind, measured_at);

CREATE INDEX idx_slo_project
ON performance_slos(project_id)
WHERE enabled = TRUE;

-- ------------------------------------------------------------
-- State transition validation
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION validate_run_transition()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.status <> 'created' THEN
            RAISE EXCEPTION
                'New benchmark runs must start in created state';
        END IF;

        RETURN NEW;
    END IF;

    IF OLD.status = NEW.status THEN
        RETURN NEW;
    END IF;

    IF OLD.status IN ('completed', 'failed', 'cancelled') THEN
        RAISE EXCEPTION
            'Terminal benchmark state % cannot be changed',
            OLD.status;
    END IF;

    IF NOT (
        (OLD.status = 'created'
            AND NEW.status IN ('queued', 'cancelled'))
        OR
        (OLD.status = 'queued'
            AND NEW.status IN ('warming_up', 'failed', 'cancelled'))
        OR
        (OLD.status = 'warming_up'
            AND NEW.status IN ('running', 'failed', 'cancelled'))
        OR
        (OLD.status = 'running'
            AND NEW.status IN ('completed', 'failed', 'cancelled'))
    ) THEN
        RAISE EXCEPTION
            'Invalid benchmark transition: % -> %',
            OLD.status, NEW.status;
    END IF;

    IF NEW.status IN ('warming_up', 'running')
       AND NEW.started_at IS NULL THEN
        NEW.started_at := NOW();
    END IF;

    IF NEW.status IN ('completed', 'failed', 'cancelled') THEN
        NEW.completed_at := COALESCE(NEW.completed_at, NOW());
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_run_transition
BEFORE INSERT OR UPDATE OF status
ON benchmark_runs
FOR EACH ROW
EXECUTE FUNCTION validate_run_transition();

-- ------------------------------------------------------------
-- Audit trigger
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION audit_run_transition()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        INSERT INTO benchmark_audit(
            run_id,
            previous_status,
            new_status,
            details
        )
        VALUES (
            NEW.run_id,
            NULL,
            NEW.status,
            '{"event":"run_created"}'
        );

    ELSIF OLD.status <> NEW.status THEN
        INSERT INTO benchmark_audit(
            run_id,
            previous_status,
            new_status,
            details
        )
        VALUES (
            NEW.run_id,
            OLD.status,
            NEW.status,
            jsonb_build_object(
                'event', 'status_changed',
                'error', NEW.error_message
            )
        );
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_audit_run
AFTER INSERT OR UPDATE OF status
ON benchmark_runs
FOR EACH ROW
EXECUTE FUNCTION audit_run_transition();

-- ------------------------------------------------------------
-- State transition procedure
-- ------------------------------------------------------------

CREATE OR REPLACE PROCEDURE transition_run(
    p_run_id UUID,
    p_new_status run_status,
    p_error TEXT DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE benchmark_runs
    SET status = p_new_status,
        error_message = p_error
    WHERE run_id = p_run_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Benchmark run % does not exist', p_run_id;
    END IF;
END;
$$;

-- ------------------------------------------------------------
-- Measurement insertion procedure
-- ------------------------------------------------------------

CREATE OR REPLACE PROCEDURE record_measurement(
    p_run_id UUID,
    p_operation workload_operation,
    p_latency_ms NUMERIC,
    p_successful BOOLEAN,
    p_status_code INTEGER DEFAULT NULL,
    p_response_bytes BIGINT DEFAULT 0,
    p_error_category VARCHAR DEFAULT NULL
)
LANGUAGE plpgsql
AS $$
DECLARE
    current_status run_status;
BEGIN
    IF p_latency_ms IS NULL OR p_latency_ms < 0 THEN
        RAISE EXCEPTION 'Latency must be non-negative';
    END IF;

    IF p_response_bytes < 0 THEN
        RAISE EXCEPTION 'Response bytes cannot be negative';
    END IF;

    SELECT status
    INTO current_status
    FROM benchmark_runs
    WHERE run_id = p_run_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Benchmark run does not exist';
    END IF;

    IF current_status <> 'running' THEN
        RAISE EXCEPTION
            'Measurements require running state, received %',
            current_status;
    END IF;

    INSERT INTO performance_measurements(
        run_id,
        operation,
        latency_ms,
        successful,
        status_code,
        response_bytes,
        error_category
    )
    VALUES (
        p_run_id,
        p_operation,
        p_latency_ms,
        p_successful,
        p_status_code,
        p_response_bytes,
        p_error_category
    );

    UPDATE benchmark_runs
    SET total_requests = total_requests + 1,
        successful_requests =
            successful_requests + CASE WHEN p_successful THEN 1 ELSE 0 END,
        failed_requests =
            failed_requests + CASE WHEN p_successful THEN 0 ELSE 1 END
    WHERE run_id = p_run_id;
END;
$$;

-- ------------------------------------------------------------
-- Performance report view
-- ------------------------------------------------------------

CREATE OR REPLACE VIEW benchmark_performance_summary AS
SELECT
    r.run_id,
    w.workload_name,
    e.environment_name,
    e.application_version,
    r.status,
    r.total_requests,
    r.successful_requests,
    r.failed_requests,

    ROUND(
        r.successful_requests::NUMERIC /
        NULLIF(r.total_requests, 0) * 100,
        3
    ) AS success_percentage,

    ROUND(AVG(m.latency_ms), 3) AS mean_latency_ms,

    ROUND(
        percentile_cont(0.50)
        WITHIN GROUP (ORDER BY m.latency_ms)::NUMERIC,
        3
    ) AS p50_latency_ms,

    ROUND(
        percentile_cont(0.90)
        WITHIN GROUP (ORDER BY m.latency_ms)::NUMERIC,
        3
    ) AS p90_latency_ms,

    ROUND(
        percentile_cont(0.95)
        WITHIN GROUP (ORDER BY m.latency_ms)::NUMERIC,
        3
    ) AS p95_latency_ms,

    ROUND(
        percentile_cont(0.99)
        WITHIN GROUP (ORDER BY m.latency_ms)::NUMERIC,
        3
    ) AS p99_latency_ms,

    ROUND(
        MAX(m.latency_ms),
        3
    ) AS maximum_latency_ms,

    ROUND(
        SUM(m.response_bytes)::NUMERIC /
        NULLIF(r.actual_duration_seconds, 0),
        3
    ) AS response_bytes_per_second,

    r.achieved_rps,
    r.created_at

FROM benchmark_runs r

JOIN workload_profiles w
    ON w.workload_id = r.workload_id

JOIN benchmark_environments e
    ON e.environment_id = r.environment_id

LEFT JOIN performance_measurements m
    ON m.run_id = r.run_id

GROUP BY
    r.run_id,
    w.workload_name,
    e.environment_name,
    e.application_version,
    r.status,
    r.total_requests,
    r.successful_requests,
    r.failed_requests,
    r.actual_duration_seconds,
    r.achieved_rps,
    r.created_at;

-- ------------------------------------------------------------
-- SLO evaluation function
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION evaluate_slo(
    p_run_id UUID,
    p_slo_id BIGINT
)
RETURNS JSONB
LANGUAGE plpgsql
AS $$
DECLARE
    slo RECORD;
    metrics RECORD;
    violations JSONB := '[]'::JSONB;
    passed BOOLEAN := TRUE;
    observed JSONB;
    result JSONB;
BEGIN
    SELECT *
    INTO slo
    FROM performance_slos
    WHERE slo_id = p_slo_id
      AND enabled = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Enabled SLO not found';
    END IF;

    SELECT
        r.status,
        r.total_requests,
        r.failed_requests,
        AVG(m.latency_ms) AS mean_latency,
        percentile_cont(0.95)
            WITHIN GROUP (ORDER BY m.latency_ms) AS p95,
        percentile_cont(0.99)
            WITHIN GROUP (ORDER BY m.latency_ms) AS p99,
        MAX(CASE
            WHEN rm.measurement_kind = 'cpu'
            THEN rm.metric_value
        END) AS cpu,
        MAX(CASE
            WHEN rm.measurement_kind = 'memory'
            THEN rm.metric_value
        END) AS memory
    INTO metrics
    FROM benchmark_runs r
    LEFT JOIN performance_measurements m
        ON m.run_id = r.run_id
    LEFT JOIN resource_measurements rm
        ON rm.run_id = r.run_id
    WHERE r.run_id = p_run_id
    GROUP BY r.run_id, r.status, r.total_requests, r.failed_requests;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Benchmark run not found';
    END IF;

    IF metrics.status <> 'completed' THEN
        RAISE EXCEPTION 'Only completed runs can be evaluated';
    END IF;

    IF metrics.total_requests = 0 THEN
        RAISE EXCEPTION 'Cannot evaluate an empty benchmark';
    END IF;

    IF slo.maximum_p95_latency_ms IS NOT NULL
       AND metrics.p95 > slo.maximum_p95_latency_ms THEN

        passed := FALSE;

        violations := violations || jsonb_build_array(
            jsonb_build_object(
                'metric', 'p95_latency_ms',
                'observed', metrics.p95,
                'maximum', slo.maximum_p95_latency_ms
            )
        );
    END IF;

    IF slo.maximum_p99_latency_ms IS NOT NULL
       AND metrics.p99 > slo.maximum_p99_latency_ms THEN

        passed := FALSE;

        violations := violations || jsonb_build_array(
            jsonb_build_object(
                'metric', 'p99_latency_ms',
                'observed', metrics.p99,
                'maximum', slo.maximum_p99_latency_ms
            )
        );
    END IF;

    IF slo.maximum_error_rate IS NOT NULL
       AND metrics.failed_requests::NUMERIC /
           NULLIF(metrics.total_requests, 0)
           > slo.maximum_error_rate THEN

        passed := FALSE;

        violations := violations || jsonb_build_array(
            jsonb_build_object(
                'metric', 'error_rate',
                'observed',
                metrics.failed_requests::NUMERIC /
                    metrics.total_requests,
                'maximum', slo.maximum_error_rate
            )
        );
    END IF;

    IF slo.maximum_cpu_percent IS NOT NULL
       AND (
           metrics.cpu IS NULL
           OR metrics.cpu > slo.maximum_cpu_percent
       ) THEN

        passed := FALSE;

        violations := violations || jsonb_build_array(
            jsonb_build_object(
                'metric', 'cpu_percent',
                'observed', metrics.cpu,
                'maximum', slo.maximum_cpu_percent
            )
        );
    END IF;

    IF slo.maximum_memory_mb IS NOT NULL
       AND (
           metrics.memory IS NULL
           OR metrics.memory > slo.maximum_memory_mb
       ) THEN

        passed := FALSE;

        violations := violations || jsonb_build_array(
            jsonb_build_object(
                'metric', 'memory_mb',
                'observed', metrics.memory,
                'maximum', slo.maximum_memory_mb
            )
        );
    END IF;

    observed := jsonb_build_object(
        'p95_latency_ms', metrics.p95,
        'p99_latency_ms', metrics.p99,
        'mean_latency_ms', metrics.mean_latency,
        'total_requests', metrics.total_requests,
        'failed_requests', metrics.failed_requests,
        'cpu_percent', metrics.cpu,
        'memory_mb', metrics.memory
    );

    INSERT INTO slo_evaluations(
        run_id,
        slo_id,
        passed,
        observed_metrics,
        violations
    )
    VALUES (
        p_run_id,
        p_slo_id,
        passed,
        observed,
        violations
    )
    ON CONFLICT (run_id, slo_id)
    DO UPDATE SET
        passed = EXCLUDED.passed,
        observed_metrics = EXCLUDED.observed_metrics,
        violations = EXCLUDED.violations,
        evaluated_at = NOW();

    result := jsonb_build_object(
        'run_id', p_run_id,
        'slo_id', p_slo_id,
        'passed', passed,
        'observed', observed,
        'violations', violations
    );

    RETURN result;
END;
$$;

-- ------------------------------------------------------------
-- Sample records
-- ------------------------------------------------------------

INSERT INTO benchmark_users(username, email)
VALUES
    ('performance_admin', 'performance@example.org'),
    ('test_engineer', 'engineer@example.org'),
    ('developer_one', 'developer@example.org');

INSERT INTO projects(project_name, owner_id, description)
VALUES
    (
        'Enterprise API Platform',
        1,
        'API performance and capacity benchmarking'
    );

INSERT INTO workload_profiles(
    project_id,
    workload_name,
    distribution,
    target_rps,
    concurrency,
    duration_seconds,
    warmup_seconds,
    read_percentage,
    write_percentage,
    random_seed
)
VALUES
    (
        1,
        'Baseline Read Heavy',
        'read_heavy',
        500,
        50,
        120,
        15,
        80,
        20,
        42
    ),
    (
        1,
        'Peak Write Heavy',
        'write_heavy',
        1000,
        100,
        180,
        20,
        20,
        80,
        43
    ),
    (
        1,
        'Burst Capacity',
        'burst',
        2000,
        200,
        60,
        10,
        60,
        40,
        44
    );

INSERT INTO benchmark_environments(
    project_id,
    environment_name,
    application_version,
    environment_type,
    cpu_cores,
    memory_mb,
    operating_system,
    database_version,
    configuration
)
VALUES
    (
        1,
        'Staging',
        '1.0.0',
        'staging',
        8,
        16384,
        'Linux',
        'PostgreSQL 18',
        '{"region":"ap-south-1","replicas":2}'
    ),
    (
        1,
        'Production Replica',
        '1.0.0',
        'production-like',
        16,
        32768,
        'Linux',
        'PostgreSQL 18',
        '{"region":"ap-south-1","replicas":4}'
    );

INSERT INTO performance_slos(
    project_id,
    slo_name,
    maximum_p95_latency_ms,
    maximum_p99_latency_ms,
    minimum_throughput_rps,
    maximum_error_rate,
    maximum_cpu_percent,
    maximum_memory_mb
)
VALUES
    (
        1,
        'Standard API SLO',
        200,
        500,
        100,
        0.01000,
        85,
        12000
    ),
    (
        1,
        'Strict API SLO',
        100,
        250,
        500,
        0.00100,
        75,
        10000
    );

-- ------------------------------------------------------------
-- Sample execution
-- ------------------------------------------------------------

DO $$
DECLARE
    v_run_id UUID;
    v_environment_id BIGINT;
BEGIN
    SELECT environment_id
    INTO v_environment_id
    FROM benchmark_environments
    WHERE environment_name = 'Staging'
    LIMIT 1;

    INSERT INTO benchmark_runs(
        workload_id,
        environment_id,
        executed_by,
        metadata
    )
    VALUES (
        1,
        v_environment_id,
        2,
        '{"source":"sample_execution","version":"1.0"}'
    )
    RETURNING run_id INTO v_run_id;

    CALL transition_run(v_run_id, 'queued');
    CALL transition_run(v_run_id, 'warming_up');
    CALL transition_run(v_run_id, 'running');

    CALL record_measurement(
        v_run_id, 'http_get', 45.2, TRUE, 200, 1200
    );

    CALL record_measurement(
        v_run_id, 'http_get', 62.8, TRUE, 200, 1500
    );

    CALL record_measurement(
        v_run_id, 'http_get', 89.4, TRUE, 200, 1800
    );

    CALL record_measurement(
        v_run_id, 'http_get', 410.5, FALSE, 503, 0, 'SERVICE_UNAVAILABLE'
    );

    CALL record_measurement(
        v_run_id, 'http_post', 75.6, TRUE, 201, 900
    );

    INSERT INTO resource_measurements(
        run_id,
        measurement_kind,
        metric_value,
        unit
    )
    VALUES
        (v_run_id, 'cpu', 72.5, 'percent'),
        (v_run_id, 'memory', 8192, 'MB');

    UPDATE benchmark_runs
    SET actual_duration_seconds = 10,
        achieved_rps = 0.5
    WHERE run_id = v_run_id;

    CALL transition_run(v_run_id, 'completed');
END;
$$;

-- ------------------------------------------------------------
-- Reporting query 1: Run summaries
-- ------------------------------------------------------------

SELECT *
FROM benchmark_performance_summary
ORDER BY created_at DESC;

-- ------------------------------------------------------------
-- Reporting query 2: Error analysis
-- ------------------------------------------------------------

SELECT
    run_id,
    error_category,
    COUNT(*) AS error_count,
    ROUND(AVG(latency_ms), 3) AS average_latency_ms
FROM performance_measurements
WHERE successful = FALSE
GROUP BY run_id, error_category
ORDER BY error_count DESC;

-- ------------------------------------------------------------
-- Reporting query 3: Workload distribution
-- ------------------------------------------------------------

SELECT
    r.run_id,
    m.operation,
    COUNT(*) AS operation_count,
    ROUND(
        COUNT(*)::NUMERIC /
        NULLIF(r.total_requests, 0) * 100,
        2
    ) AS percentage
FROM benchmark_runs r
JOIN performance_measurements m
    ON m.run_id = r.run_id
GROUP BY r.run_id, m.operation, r.total_requests
ORDER BY r.run_id, operation_count DESC;

-- ------------------------------------------------------------
-- Reporting query 4: Time-bucketed latency
-- ------------------------------------------------------------

SELECT
    date_trunc('minute', measured_at) AS time_bucket,
    COUNT(*) AS requests,
    ROUND(AVG(latency_ms), 3) AS average_latency,
    ROUND(MAX(latency_ms), 3) AS maximum_latency
FROM performance_measurements
GROUP BY date_trunc('minute', measured_at)
ORDER BY time_bucket;

-- ------------------------------------------------------------
-- Reporting query 5: Running average by run
-- ------------------------------------------------------------

WITH ordered_metrics AS (
    SELECT
        run_id,
        measured_at,
        latency_ms,
        AVG(latency_ms) OVER (
            PARTITION BY run_id
            ORDER BY measured_at
            ROWS BETWEEN 9 PRECEDING AND CURRENT ROW
        ) AS moving_average_latency
    FROM performance_measurements
)
SELECT *
FROM ordered_metrics
ORDER BY run_id, measured_at;

-- ------------------------------------------------------------
-- Reporting query 6: Evaluate standard SLO
-- ------------------------------------------------------------

SELECT evaluate_slo(
    run_id,
    1
)
FROM benchmark_runs
WHERE status = 'completed'
ORDER BY created_at DESC
LIMIT 1;

-- ------------------------------------------------------------
-- Reporting query 7: SLO results
-- ------------------------------------------------------------

SELECT
    r.run_id,
    s.slo_name,
    e.passed,
    e.observed_metrics,
    e.violations,
    e.evaluated_at
FROM slo_evaluations e
JOIN benchmark_runs r
    ON r.run_id = e.run_id
JOIN performance_slos s
    ON s.slo_id = e.slo_id
ORDER BY e.evaluated_at DESC;

-- ------------------------------------------------------------
-- Reporting query 8: Latest versus previous run
-- ------------------------------------------------------------

WITH ranked_runs AS (
    SELECT
        r.run_id,
        r.workload_id,
        r.created_at,
        s.p95_latency_ms,
        s.achieved_rps,
        ROW_NUMBER() OVER (
            PARTITION BY r.workload_id
            ORDER BY r.created_at DESC
        ) AS run_rank
    FROM benchmark_runs r
    JOIN benchmark_performance_summary s
        ON s.run_id = r.run_id
    WHERE r.status = 'completed'
)
SELECT
    current_run.workload_id,
    current_run.p95_latency_ms AS current_p95,
    previous_run.p95_latency_ms AS previous_p95,

    ROUND(
        (
            current_run.p95_latency_ms -
            previous_run.p95_latency_ms
        ) /
        NULLIF(previous_run.p95_latency_ms, 0) * 100,
        2
    ) AS latency_change_percent,

    current_run.achieved_rps AS current_rps,
    previous_run.achieved_rps AS previous_rps

FROM ranked_runs current_run
JOIN ranked_runs previous_run
    ON previous_run.workload_id = current_run.workload_id
   AND previous_run.run_rank = 2
WHERE current_run.run_rank = 1;

-- ------------------------------------------------------------
-- Data quality validation
-- ------------------------------------------------------------

SELECT
    run_id,
    total_requests,
    successful_requests,
    failed_requests,
    CASE
        WHEN total_requests =
            successful_requests + failed_requests
        THEN 'VALID'
        ELSE 'INVALID'
    END AS accounting_status
FROM benchmark_runs;

-- ------------------------------------------------------------
-- Operational monitoring
-- ------------------------------------------------------------

SELECT
    status,
    COUNT(*) AS run_count,
    MIN(created_at) AS oldest_run,
    MAX(created_at) AS newest_run
FROM benchmark_runs
GROUP BY status
ORDER BY status;

COMMIT;

-- ============================================================
-- Production considerations:
--
-- 1. Grant execution of procedures to a restricted service role.
-- 2. Do not grant unrestricted table modification to benchmark clients.
-- 3. Use parameterized SQL from application services.
-- 4. Partition performance_measurements by measured_at or run_id
--    when data volume justifies partition management.
-- 5. Retain raw measurements according to an explicit retention policy.
-- 6. Run ANALYZE after substantial data ingestion.
-- 7. Evaluate SLOs only after the execution is completed.
-- 8. Use consistent units across all resource measurements.
-- 9. Keep benchmark workloads isolated from production unless authorized.
-- 10. Use external orchestration for distributed worker coordination.
-- ============================================================
