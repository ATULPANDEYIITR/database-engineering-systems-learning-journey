-- PostgreSQL 15+
-- Concurrent load-testing simulation and performance analysis.
-- No external extensions or additional tables are required.

BEGIN;

SET LOCAL statement_timeout = '60s';
SET LOCAL lock_timeout = '5s';

DO $load_test$
DECLARE
    -- Test configuration
    v_duration_seconds NUMERIC := 5;
    v_concurrency INTEGER := 10;
    v_service_ms INTEGER := 10;

    -- Measurement variables
    v_completed BIGINT;
    v_throughput NUMERIC;
    v_average NUMERIC;
    v_minimum NUMERIC;
    v_maximum NUMERIC;
    v_p50 NUMERIC;
    v_p95 NUMERIC;
    v_p99 NUMERIC;
    v_max_concurrency INTEGER;
    v_elapsed NUMERIC;

    v_started TIMESTAMPTZ;
    v_finished TIMESTAMPTZ;
BEGIN
    -- Input validation
    IF v_duration_seconds <= 0 OR v_duration_seconds > 3600 THEN
        RAISE EXCEPTION
            'Duration must be between 0 and 3600 seconds.';
    END IF;

    IF v_concurrency < 1 OR v_concurrency > 1000 THEN
        RAISE EXCEPTION
            'Concurrency must be between 1 and 1000.';
    END IF;

    IF v_service_ms < 1 OR v_service_ms > 60000 THEN
        RAISE EXCEPTION
            'Service time must be between 1 and 60000 ms.';
    END IF;

    v_started := clock_timestamp();

    -- Temporary table for simulated request measurements.
    CREATE TEMP TABLE load_test_samples (
        request_id BIGINT PRIMARY KEY,
        virtual_user INTEGER NOT NULL,
        latency_ms NUMERIC NOT NULL,
        status_code INTEGER NOT NULL,
        simulated_timestamp NUMERIC NOT NULL,
        CHECK (virtual_user >= 1),
        CHECK (latency_ms > 0),
        CHECK (status_code BETWEEN 100 AND 599)
    ) ON COMMIT DROP;

    /*
       Generate deterministic synthetic request observations.

       Each virtual user processes one request per service interval.
       The latency variation represents small service-time fluctuations.
       This is a mathematical simulation, not a real network benchmark.
    */
    INSERT INTO load_test_samples (
        request_id,
        virtual_user,
        latency_ms,
        status_code,
        simulated_timestamp
    )
    SELECT
        request_number,
        virtual_user,
        v_service_ms::NUMERIC +
            (request_number % 7) * 0.1,
        200,
        ((request_number - 1) / v_concurrency)
            * v_service_ms::NUMERIC
    FROM generate_series(
        1::BIGINT,
        FLOOR(
            v_duration_seconds * 1000 *
            v_concurrency / v_service_ms
        )::BIGINT
    ) AS requests(request_number)
    CROSS JOIN LATERAL (
        SELECT
            ((requests.request_number - 1) % v_concurrency + 1)::INTEGER
            AS virtual_user
    ) AS users;

    v_finished := clock_timestamp();

    -- Calculate test execution time.
    v_elapsed := EXTRACT(
        EPOCH FROM (v_finished - v_started)
    );

    -- Calculate throughput and latency statistics.
    SELECT
        COUNT(*),
        AVG(latency_ms),
        MIN(latency_ms),
        MAX(latency_ms),
        PERCENTILE_CONT(0.50)
            WITHIN GROUP (ORDER BY latency_ms),
        PERCENTILE_CONT(0.95)
            WITHIN GROUP (ORDER BY latency_ms),
        PERCENTILE_CONT(0.99)
            WITHIN GROUP (ORDER BY latency_ms),
        COUNT(DISTINCT virtual_user)
    INTO
        v_completed,
        v_average,
        v_minimum,
        v_maximum,
        v_p50,
        v_p95,
        v_p99,
        v_max_concurrency
    FROM load_test_samples;

    IF v_completed = 0 OR v_elapsed <= 0 THEN
        RAISE EXCEPTION 'No valid load-test measurements generated.';
    END IF;

    v_throughput := v_completed / v_duration_seconds;

    -- Display report.
    RAISE NOTICE '========== LOAD TEST REPORT ==========';
    RAISE NOTICE 'Configured duration   : % seconds',
        v_duration_seconds;
    RAISE NOTICE 'Measurement runtime   : % seconds',
        ROUND(v_elapsed, 3);
    RAISE NOTICE 'Completed requests    : %',
        v_completed;
    RAISE NOTICE 'Throughput            : % requests/sec',
        ROUND(v_throughput, 2);
    RAISE NOTICE 'Average latency       : % ms',
        ROUND(v_average, 3);
    RAISE NOTICE 'Minimum latency       : % ms',
        ROUND(v_minimum, 3);
    RAISE NOTICE 'Maximum latency       : % ms',
        ROUND(v_maximum, 3);
    RAISE NOTICE 'P50 latency           : % ms',
        ROUND(v_p50, 3);
    RAISE NOTICE 'P95 latency           : % ms',
        ROUND(v_p95, 3);
    RAISE NOTICE 'P99 latency           : % ms',
        ROUND(v_p99, 3);
    RAISE NOTICE 'Maximum concurrency   : %',
        v_max_concurrency;
    RAISE NOTICE '======================================';

    -- Return structured results for SQL clients.
    CREATE TEMP TABLE load_test_report (
        metric VARCHAR(50) PRIMARY KEY,
        metric_value NUMERIC NOT NULL,
        unit VARCHAR(30) NOT NULL
    ) ON COMMIT DROP;

    INSERT INTO load_test_report VALUES
        ('duration', v_duration_seconds, 'seconds'),
        ('measurement_runtime', v_elapsed, 'seconds'),
        ('completed_requests', v_completed, 'requests'),
        ('throughput', v_throughput, 'requests/second'),
        ('average_latency', v_average, 'milliseconds'),
        ('minimum_latency', v_minimum, 'milliseconds'),
        ('maximum_latency', v_maximum, 'milliseconds'),
        ('p50_latency', v_p50, 'milliseconds'),
        ('p95_latency', v_p95, 'milliseconds'),
        ('p99_latency', v_p99, 'milliseconds'),
        ('maximum_concurrency', v_max_concurrency, 'users');

END;
$load_test$;

SELECT metric, ROUND(metric_value, 3) AS metric_value, unit
FROM load_test_report
ORDER BY CASE metric
    WHEN 'duration' THEN 1
    WHEN 'measurement_runtime' THEN 2
    WHEN 'completed_requests' THEN 3
    WHEN 'throughput' THEN 4
    WHEN 'average_latency' THEN 5
    WHEN 'minimum_latency' THEN 6
    WHEN 'maximum_latency' THEN 7
    WHEN 'p50_latency' THEN 8
    WHEN 'p95_latency' THEN 9
    WHEN 'p99_latency' THEN 10
    WHEN 'maximum_concurrency' THEN 11
END;

COMMIT;
