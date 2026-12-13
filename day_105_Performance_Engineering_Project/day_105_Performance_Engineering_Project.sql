/*
===============================================================================
PERFORMANCE ENGINEERING PROJECT
Tune a Deliberately Slow Database Workload
PostgreSQL 15+

Demonstrations:
1. Database initialization.
2. Synthetic dataset generation.
3. Baseline N+1 workload.
4. Slow query execution plan.
5. Index creation.
6. Optimized JOIN and aggregation.
7. EXPLAIN ANALYZE comparison.
8. Result consistency verification.
9. Benchmark reporting.

Execution:
    psql -U postgres -d performance_lab -f performance_engineering.sql

WARNING:
    This script drops and recreates its own benchmark tables.
    Execute only in a dedicated test database.
===============================================================================
*/

\set ON_ERROR_STOP on

SET statement_timeout = '120 seconds';
SET lock_timeout = '10 seconds';

-- ============================================================================
-- 1. CLEAN INITIALIZATION
-- ============================================================================

DROP TABLE IF EXISTS performance_results CASCADE;
DROP TABLE IF EXISTS orders CASCADE;
DROP TABLE IF EXISTS customers CASCADE;

CREATE TABLE customers (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    email VARCHAR(255) NOT NULL UNIQUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE orders (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id BIGINT NOT NULL
        REFERENCES customers(id),
    amount NUMERIC(12, 2) NOT NULL
        CHECK (amount >= 0),
    status VARCHAR(20) NOT NULL
        CHECK (status IN ('completed', 'pending', 'cancelled')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE performance_results (
    id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    workload_name VARCHAR(100) NOT NULL,
    execution_time_ms NUMERIC(14, 3) NOT NULL,
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ============================================================================
-- 2. DATA GENERATION
-- ============================================================================

INSERT INTO customers (name, email)
SELECT
    'Customer ' || n,
    'customer' || n || '@example.com'
FROM generate_series(1, 2000) AS n;

INSERT INTO orders (
    customer_id,
    amount,
    status,
    created_at
)
SELECT
    customer_id,
    (50 + order_number * 13.75)::NUMERIC(12, 2),
    CASE
        WHEN order_number % 3 = 0 THEN 'completed'
        WHEN order_number % 3 = 1 THEN 'pending'
        ELSE 'cancelled'
    END,
    NOW() - (order_number || ' days')::INTERVAL
FROM generate_series(1, 2000) AS customer_id
CROSS JOIN generate_series(1, 10) AS order_number;

ANALYZE customers;
ANALYZE orders;

SELECT
    (SELECT COUNT(*) FROM customers) AS customer_count,
    (SELECT COUNT(*) FROM orders) AS order_count;

-- ============================================================================
-- 3. BASELINE QUERY: N+1 WORKLOAD
-- ============================================================================

/*
The following PL/pgSQL function intentionally executes one query
per customer. It demonstrates the overhead of repeated queries.

The repeated customer-specific lookup is the database equivalent
of an N+1 application query pattern.
*/

CREATE OR REPLACE FUNCTION run_slow_workload()
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    customer_record RECORD;
    order_count BIGINT;
    total_amount NUMERIC(14, 2);
    processed_count BIGINT := 0;
BEGIN
    FOR customer_record IN
        SELECT id
        FROM customers
        ORDER BY id
    LOOP
        SELECT
            COUNT(*),
            COALESCE(SUM(amount), 0)
        INTO
            order_count,
            total_amount
        FROM orders
        WHERE customer_id = customer_record.id
          AND status = 'completed';

        processed_count := processed_count + 1;
    END LOOP;

    RETURN processed_count;
END;
$$;

-- Baseline execution plan.

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT
    c.id,
    (
        SELECT COUNT(*)
        FROM orders o
        WHERE o.customer_id = c.id
          AND o.status = 'completed'
    ) AS total_orders,
    (
        SELECT COALESCE(SUM(amount), 0)
        FROM orders o
        WHERE o.customer_id = c.id
          AND o.status = 'completed'
    ) AS total_amount
FROM customers c
ORDER BY c.id;

-- Baseline function benchmark.

DO $$
DECLARE
    started_at TIMESTAMPTZ;
    elapsed_ms NUMERIC(14, 3);
    iteration INTEGER;
BEGIN
    FOR iteration IN 1..5 LOOP
        started_at := clock_timestamp();

        PERFORM run_slow_workload();

        elapsed_ms :=
            EXTRACT(
                EPOCH FROM clock_timestamp() - started_at
            ) * 1000;

        INSERT INTO performance_results (
            workload_name,
            execution_time_ms
        )
        VALUES (
            'Baseline N+1 workload',
            elapsed_ms
        );
    END LOOP;
END;
$$;

-- ============================================================================
-- 4. INDEX OPTIMIZATION
-- ============================================================================

/*
Composite index:
    customer_id supports customer filtering.
    status supports completed-order filtering.

The second index supports time-based filtering and reporting.
*/

CREATE INDEX idx_orders_customer_status
ON orders (customer_id, status);

CREATE INDEX idx_orders_created_at
ON orders (created_at);

ANALYZE customers;
ANALYZE orders;

-- ============================================================================
-- 5. OPTIMIZED QUERY
-- ============================================================================

/*
Improvements:
- Single JOIN instead of repeated customer-specific queries.
- GROUP BY performs aggregation within PostgreSQL.
- FILTER limits aggregate calculations to completed orders.
- LEFT JOIN preserves customers without orders.
*/

CREATE OR REPLACE VIEW optimized_customer_summary AS
SELECT
    c.id AS customer_id,
    c.name,
    COUNT(o.id) FILTER (
        WHERE o.status = 'completed'
    ) AS total_orders,
    COALESCE(
        SUM(o.amount) FILTER (
            WHERE o.status = 'completed'
        ),
        0
    ) AS total_amount
FROM customers c
LEFT JOIN orders o
    ON o.customer_id = c.id
GROUP BY
    c.id,
    c.name;

-- Inspect optimized execution plan.

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT *
FROM optimized_customer_summary
ORDER BY customer_id;

-- ============================================================================
-- 6. OPTIMIZED WORKLOAD BENCHMARK
-- ============================================================================

CREATE OR REPLACE FUNCTION run_optimized_workload()
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    processed_count BIGINT;
BEGIN
    SELECT COUNT(*)
    INTO processed_count
    FROM optimized_customer_summary;

    RETURN processed_count;
END;
$$;

DO $$
DECLARE
    started_at TIMESTAMPTZ;
    elapsed_ms NUMERIC(14, 3);
    iteration INTEGER;
BEGIN
    FOR iteration IN 1..5 LOOP
        started_at := clock_timestamp();

        PERFORM run_optimized_workload();

        elapsed_ms :=
            EXTRACT(
                EPOCH FROM clock_timestamp() - started_at
            ) * 1000;

        INSERT INTO performance_results (
            workload_name,
            execution_time_ms
        )
        VALUES (
            'Optimized JOIN workload',
            elapsed_ms
        );
    END LOOP;
END;
$$;

-- ============================================================================
-- 7. DATA CONSISTENCY VALIDATION
-- ============================================================================

DO $$
DECLARE
    baseline_count BIGINT;
    optimized_count BIGINT;
    mismatch_count BIGINT;
BEGIN
    SELECT COUNT(*)
    INTO baseline_count
    FROM customers;

    SELECT COUNT(*)
    INTO optimized_count
    FROM optimized_customer_summary;

    IF baseline_count <> optimized_count THEN
        RAISE EXCEPTION
            'Customer count mismatch: baseline %, optimized %',
            baseline_count,
            optimized_count;
    END IF;

    SELECT COUNT(*)
    INTO mismatch_count
    FROM (
        SELECT
            c.id AS customer_id,
            COUNT(o.id) FILTER (
                WHERE o.status = 'completed'
            ) AS total_orders,
            COALESCE(
                SUM(o.amount) FILTER (
                    WHERE o.status = 'completed'
                ),
                0
            ) AS total_amount
        FROM customers c
        LEFT JOIN orders o
            ON o.customer_id = c.id
        GROUP BY c.id

        EXCEPT

        SELECT
            customer_id,
            total_orders,
            total_amount
        FROM optimized_customer_summary
    ) differences;

    IF mismatch_count <> 0 THEN
        RAISE EXCEPTION
            'Data consistency verification failed.';
    END IF;

    RAISE NOTICE
        'Data validation successful. Customers: %',
        optimized_count;
END;
$$;

-- ============================================================================
-- 8. PERFORMANCE REPORT
-- ============================================================================

SELECT
    workload_name,
    COUNT(*) AS benchmark_runs,
    ROUND(AVG(execution_time_ms), 3) AS average_ms,
    ROUND(
        PERCENTILE_CONT(0.5)
        WITHIN GROUP (ORDER BY execution_time_ms)::NUMERIC,
        3
    ) AS median_ms,
    ROUND(MIN(execution_time_ms), 3) AS minimum_ms,
    ROUND(MAX(execution_time_ms), 3) AS maximum_ms
FROM performance_results
GROUP BY workload_name
ORDER BY workload_name;

WITH benchmark_comparison AS (
    SELECT
        workload_name,
        AVG(execution_time_ms) AS average_ms
    FROM performance_results
    GROUP BY workload_name
),
baseline AS (
    SELECT average_ms
    FROM benchmark_comparison
    WHERE workload_name = 'Baseline N+1 workload'
),
optimized AS (
    SELECT average_ms
    FROM benchmark_comparison
    WHERE workload_name = 'Optimized JOIN workload'
)
SELECT
    ROUND(b.average_ms::NUMERIC, 3) AS baseline_ms,
    ROUND(o.average_ms::NUMERIC, 3) AS optimized_ms,
    ROUND(
        (b.average_ms / NULLIF(o.average_ms, 0))::NUMERIC,
        2
    ) AS speedup_factor,
    ROUND(
        (
            1 - o.average_ms / NULLIF(b.average_ms, 0)
        )::NUMERIC * 100,
        2
    ) AS execution_time_reduction_percent
FROM baseline b
CROSS JOIN optimized o;

-- ============================================================================
-- 9. INDEX AND TABLE STATISTICS
-- ============================================================================

SELECT
    schemaname,
    tablename,
    indexname,
    idx_scan,
    idx_tup_read,
    idx_tup_fetch
FROM pg_stat_user_indexes
WHERE tablename IN ('customers', 'orders')
ORDER BY tablename, indexname;

SELECT
    relname AS table_name,
    n_live_tup AS estimated_rows,
    n_dead_tup AS dead_rows,
    last_analyze,
    last_autoanalyze
FROM pg_stat_user_tables
WHERE relname IN ('customers', 'orders');

-- ============================================================================
-- 10. SAMPLE OPTIMIZED RESULTS
-- ============================================================================

SELECT *
FROM optimized_customer_summary
ORDER BY customer_id
LIMIT 10;

-- ============================================================================
-- COMPLETION
-- ============================================================================

DO $$
BEGIN
    RAISE NOTICE
        'Performance engineering benchmark completed successfully.';
END;
$$;
