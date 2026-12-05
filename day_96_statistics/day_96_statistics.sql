/*
 * PostgreSQL Statistics, Histograms, Cardinality Estimation
 * and Cost-Based Query Planning
 *
 * Compatible with PostgreSQL 14+
 *
 * Demonstrates:
 * - Relational data distributions
 * - Histograms and most-common values
 * - Distinct-value estimation
 * - Null fractions
 * - ANALYZE and statistics targets
 * - Extended statistics
 * - Cardinality estimation
 * - Join estimation
 * - EXPLAIN and EXPLAIN ANALYZE
 * - Planner cost settings
 * - Statistics freshness and maintenance
 */

BEGIN;

CREATE SCHEMA IF NOT EXISTS statistics_lab;

SET search_path TO statistics_lab, public;

-- Remove dependent objects to make the script repeatable.
DROP VIEW IF EXISTS customer_distribution_report CASCADE;
DROP VIEW IF EXISTS statistics_quality_report CASCADE;
DROP TABLE IF EXISTS query_observations CASCADE;
DROP TABLE IF EXISTS orders CASCADE;
DROP TABLE IF EXISTS customers CASCADE;

CREATE TABLE customers (
    customer_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_name TEXT NOT NULL,
    customer_segment INTEGER,
    region TEXT NOT NULL,
    annual_income NUMERIC(12, 2),
    account_status TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT valid_segment
        CHECK (customer_segment IS NULL OR customer_segment BETWEEN 1 AND 100),

    CONSTRAINT valid_income
        CHECK (annual_income IS NULL OR annual_income >= 0),

    CONSTRAINT valid_account_status
        CHECK (account_status IN ('active', 'inactive', 'suspended'))
);

CREATE TABLE orders (
    order_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id BIGINT NOT NULL REFERENCES customers(customer_id),
    order_amount NUMERIC(12, 2) NOT NULL,
    order_status TEXT NOT NULL,
    order_date DATE NOT NULL,

    CONSTRAINT valid_order_amount
        CHECK (order_amount >= 0),

    CONSTRAINT valid_order_status
        CHECK (order_status IN ('pending', 'completed', 'cancelled'))
);

CREATE TABLE query_observations (
    observation_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    query_name TEXT NOT NULL,
    estimated_rows NUMERIC(20, 2) NOT NULL,
    actual_rows NUMERIC(20, 2) NOT NULL,
    observed_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT nonnegative_estimate CHECK (estimated_rows >= 0),
    CONSTRAINT nonnegative_actual CHECK (actual_rows >= 0)
);

-- Generate a deliberately skewed customer distribution.
INSERT INTO customers (
    customer_name,
    customer_segment,
    region,
    annual_income,
    account_status
)
SELECT
    'Customer-' || i,
    CASE
        WHEN i <= 5000 THEN 1
        WHEN i <= 7500 THEN 2
        WHEN i <= 8500 THEN 3
        WHEN i <= 9500 THEN 4
        WHEN i % 100 = 0 THEN NULL
        ELSE 5 + (i % 20)
    END,
    CASE
        WHEN i % 100 < 55 THEN 'North'
        WHEN i % 100 < 80 THEN 'South'
        WHEN i % 100 < 95 THEN 'West'
        ELSE 'East'
    END,
    CASE
        WHEN i % 20 = 0 THEN 250000
        ELSE 25000 + (i % 100) * 1000
    END,
    CASE
        WHEN i % 50 = 0 THEN 'suspended'
        WHEN i % 10 = 0 THEN 'inactive'
        ELSE 'active'
    END
FROM generate_series(1, 10000) AS series(i);

-- Create a separate order distribution with nonuniform frequencies.
INSERT INTO orders (
    customer_id,
    order_amount,
    order_status,
    order_date
)
SELECT
    1 + (i % 10000),
    CASE
        WHEN i % 20 = 0 THEN 10000
        ELSE 100 + (i % 1000)
    END,
    CASE
        WHEN i % 10 < 7 THEN 'completed'
        WHEN i % 10 < 9 THEN 'pending'
        ELSE 'cancelled'
    END,
    DATE '2026-01-01' + (i % 300)
FROM generate_series(1, 50000) AS series(i);

CREATE INDEX customers_segment_idx
    ON customers(customer_segment);

CREATE INDEX customers_region_idx
    ON customers(region);

CREATE INDEX orders_customer_idx
    ON orders(customer_id);

CREATE INDEX orders_amount_idx
    ON orders(order_amount);

-- Increase the statistics sample detail for important columns.
ALTER TABLE customers
    ALTER COLUMN customer_segment SET STATISTICS 500;

ALTER TABLE customers
    ALTER COLUMN region SET STATISTICS 200;

ALTER TABLE orders
    ALTER COLUMN order_amount SET STATISTICS 300;

-- Collect initial planner statistics.
ANALYZE customers;
ANALYZE orders;

COMMIT;

-- ============================================================
-- 1. DESCRIPTIVE STATISTICS
-- ============================================================

SELECT
    COUNT(*) AS total_rows,
    COUNT(customer_segment) AS non_null_rows,
    COUNT(*) - COUNT(customer_segment) AS null_rows,
    COUNT(DISTINCT customer_segment) AS actual_distinct_values,
    MIN(customer_segment) AS minimum_segment,
    MAX(customer_segment) AS maximum_segment,
    ROUND(
        (COUNT(*) - COUNT(customer_segment))::NUMERIC
        / NULLIF(COUNT(*), 0),
        4
    ) AS null_fraction
FROM customers;

-- Compare actual distribution with frequency counts.
SELECT
    customer_segment,
    COUNT(*) AS actual_frequency,
    ROUND(
        COUNT(*)::NUMERIC /
        NULLIF((SELECT COUNT(*) FROM customers), 0),
        4
    ) AS actual_frequency_fraction
FROM customers
GROUP BY customer_segment
ORDER BY actual_frequency DESC NULLS LAST;

-- ============================================================
-- 2. HISTOGRAM AND MOST-COMMON-VALUE STATISTICS
-- ============================================================

-- PostgreSQL stores sampled column statistics in pg_stats.
SELECT
    schemaname,
    tablename,
    attname,
    null_frac,
    n_distinct,
    most_common_vals,
    most_common_freqs,
    histogram_bounds,
    correlation
FROM pg_stats
WHERE schemaname = 'statistics_lab'
  AND tablename = 'customers'
  AND attname = 'customer_segment';

-- Income distribution statistics.
SELECT
    attname,
    null_frac,
    n_distinct,
    most_common_vals,
    most_common_freqs,
    histogram_bounds
FROM pg_stats
WHERE schemaname = 'statistics_lab'
  AND tablename = 'customers'
  AND attname = 'annual_income';

-- ============================================================
-- 3. HISTOGRAM-BASED RANGE ESTIMATION
-- ============================================================

-- Compare actual range cardinality with the planner estimate.
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT customer_id, customer_segment
FROM customers
WHERE customer_segment BETWEEN 2 AND 5;

-- Range selectivity from actual data.
SELECT
    COUNT(*) AS actual_rows,
    ROUND(
        COUNT(*)::NUMERIC /
        NULLIF((SELECT COUNT(*) FROM customers), 0),
        6
    ) AS actual_selectivity
FROM customers
WHERE customer_segment BETWEEN 2 AND 5;

-- ============================================================
-- 4. MOST-COMMON-VALUE AND EQUALITY ESTIMATION
-- ============================================================

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE customer_segment = 1;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE customer_segment = 18;

-- Compare common and uncommon value frequencies.
SELECT
    customer_segment,
    COUNT(*) AS actual_rows
FROM customers
WHERE customer_segment IN (1, 2, 18, 25)
GROUP BY customer_segment
ORDER BY customer_segment;

-- ============================================================
-- 5. DISTINCT VALUE AND CARDINALITY ESTIMATION
-- ============================================================

SELECT
    COUNT(*) AS actual_rows,
    COUNT(DISTINCT customer_segment) AS actual_ndv,
    (
        SELECT n_distinct
        FROM pg_stats
        WHERE schemaname = 'statistics_lab'
          AND tablename = 'customers'
          AND attname = 'customer_segment'
    ) AS planner_ndv_estimate
FROM customers;

-- A negative n_distinct represents a fraction of table rows
-- rather than an absolute distinct-value count.

-- ============================================================
-- 6. JOIN CARDINALITY ESTIMATION
-- ============================================================

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT
    c.region,
    COUNT(*) AS order_count,
    SUM(o.order_amount) AS revenue
FROM customers c
JOIN orders o
    ON o.customer_id = c.customer_id
GROUP BY c.region;

-- Compare actual join cardinality with base-table cardinalities.
SELECT
    (SELECT COUNT(*) FROM customers) AS customer_rows,
    (SELECT COUNT(*) FROM orders) AS order_rows,
    (
        SELECT COUNT(*)
        FROM customers c
        JOIN orders o
            ON o.customer_id = c.customer_id
    ) AS actual_join_rows;

-- ============================================================
-- 7. EXTENDED STATISTICS
-- ============================================================

-- Individual column statistics can miss correlations between
-- columns. Extended statistics capture selected relationships.

CREATE STATISTICS customer_region_status_stats
    (dependencies, mcv, ndistinct)
ON region, account_status, customer_segment
FROM customers;

ANALYZE customers;

SELECT
    statistics_name,
    kinds,
    n_distinct,
    dependencies,
    most_common_vals,
    most_common_freqs
FROM pg_stats_ext
WHERE schemaname = 'statistics_lab'
  AND tablename = 'customers';

-- Test correlated predicates.
EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM customers
WHERE region = 'North'
  AND account_status = 'active';

-- ============================================================
-- 8. QUERY PLANNER COST AND ACCESS PATHS
-- ============================================================

-- PostgreSQL's cost estimates are relative planning units,
-- not execution times in milliseconds.

SHOW seq_page_cost;
SHOW random_page_cost;
SHOW cpu_tuple_cost;
SHOW cpu_operator_cost;

EXPLAIN (COSTS, VERBOSE)
SELECT *
FROM customers
WHERE customer_segment = 1;

EXPLAIN (COSTS, VERBOSE)
SELECT *
FROM customers
WHERE customer_segment = 18;

-- The following setting is session-local and is used only
-- to inspect an alternative plan.
BEGIN;

SET LOCAL enable_seqscan = OFF;

EXPLAIN
SELECT *
FROM customers
WHERE customer_segment = 18;

ROLLBACK;

-- Disabling an access method is diagnostic, not a replacement
-- for collecting accurate statistics.

-- ============================================================
-- 9. QUERY OBSERVATION AND Q-ERROR
-- ============================================================

INSERT INTO query_observations (
    query_name,
    estimated_rows,
    actual_rows
)
VALUES
    ('segment_one', 5000, 5000),
    ('segment_two', 2500, 2500),
    ('segment_eighteen', 100, 100),
    ('correlated_region_status', 4000, 5300),
    ('sample_join', 50000, 50000);

-- Q-error measures multiplicative estimation error.
-- A value of 1 indicates an exact estimate.
CREATE OR REPLACE VIEW statistics_quality_report AS
SELECT
    observation_id,
    query_name,
    estimated_rows,
    actual_rows,
    CASE
        WHEN estimated_rows = 0 AND actual_rows = 0 THEN 1
        WHEN LEAST(estimated_rows, actual_rows) = 0 THEN NULL
        ELSE
            GREATEST(estimated_rows, actual_rows)
            / LEAST(estimated_rows, actual_rows)
    END AS q_error,
    observed_at
FROM query_observations;

SELECT *
FROM statistics_quality_report
ORDER BY q_error DESC NULLS LAST;

SELECT
    COUNT(*) AS observation_count,
    ROUND(AVG(q_error), 4) AS average_q_error,
    ROUND(MAX(q_error), 4) AS maximum_q_error
FROM statistics_quality_report
WHERE q_error IS NOT NULL;

-- ============================================================
-- 10. DISTRIBUTION REPORT
-- ============================================================

CREATE OR REPLACE VIEW customer_distribution_report AS
SELECT
    region,
    account_status,
    COUNT(*) AS row_count,
    COUNT(DISTINCT customer_segment) AS segment_ndv,
    AVG(annual_income) AS average_income,
    MIN(annual_income) AS minimum_income,
    MAX(annual_income) AS maximum_income
FROM customers
GROUP BY region, account_status;

SELECT *
FROM customer_distribution_report
ORDER BY region, account_status;

-- ============================================================
-- 11. STATISTICS MAINTENANCE
-- ============================================================

-- PostgreSQL's ANALYZE collects samples for planner statistics.
-- VACUUM ANALYZE combines vacuuming and statistics collection.

ANALYZE VERBOSE customers;
ANALYZE VERBOSE orders;

-- Inspect table modification counters.
SELECT
    schemaname,
    relname,
    n_live_tup,
    n_dead_tup,
    n_mod_since_analyze,
    last_analyze,
    last_autoanalyze,
    analyze_count,
    autoanalyze_count
FROM pg_stat_user_tables
WHERE schemaname = 'statistics_lab'
ORDER BY relname;

-- Inspect table-level estimated row counts.
SELECT
    c.relname,
    c.reltuples AS estimated_rows,
    c.relpages AS estimated_pages,
    pg_size_pretty(pg_relation_size(c.oid)) AS table_size
FROM pg_class c
JOIN pg_namespace n
    ON n.oid = c.relnamespace
WHERE n.nspname = 'statistics_lab'
  AND c.relkind = 'r'
ORDER BY c.relname;

-- ============================================================
-- 12. STATISTICS VALIDATION
-- ============================================================

DO $$
DECLARE
    customer_count BIGINT;
    order_count BIGINT;
    distinct_segments BIGINT;
BEGIN
    SELECT COUNT(*) INTO customer_count
    FROM statistics_lab.customers;

    SELECT COUNT(*) INTO order_count
    FROM statistics_lab.orders;

    SELECT COUNT(DISTINCT customer_segment)
    INTO distinct_segments
    FROM statistics_lab.customers;

    IF customer_count <> 10000 THEN
        RAISE EXCEPTION
            'Unexpected customer row count: %', customer_count;
    END IF;

    IF order_count <> 50000 THEN
        RAISE EXCEPTION
            'Unexpected order row count: %', order_count;
    END IF;

    IF distinct_segments = 0 THEN
        RAISE EXCEPTION 'Distinct segment count cannot be zero.';
    END IF;

    RAISE NOTICE
        'Validation passed: customers=%, orders=%, segment NDV=%',
        customer_count,
        order_count,
        distinct_segments;
END;
$$;

-- ============================================================
-- 13. PARAMETERIZED STATISTICS INSPECTION
-- ============================================================

CREATE OR REPLACE FUNCTION inspect_column_statistics(
    requested_table TEXT,
    requested_column TEXT
)
RETURNS TABLE (
    table_name TEXT,
    column_name TEXT,
    null_fraction REAL,
    distinct_estimate REAL,
    most_common_values TEXT,
    histogram_bounds TEXT
)
LANGUAGE SQL
STABLE
AS $$
    SELECT
        p.tablename::TEXT,
        p.attname::TEXT,
        p.null_frac,
        p.n_distinct,
        p.most_common_vals::TEXT,
        p.histogram_bounds::TEXT
    FROM pg_stats p
    WHERE p.schemaname = 'statistics_lab'
      AND p.tablename = requested_table
      AND p.attname = requested_column;
$$;

SELECT *
FROM inspect_column_statistics(
    'customers',
    'customer_segment'
);

-- ============================================================
-- 14. ESTIMATION LIMITATIONS
-- ============================================================

/*
Important interpretation rules:

1. Histograms summarize sampled distributions.
2. MCV lists represent frequent values separately.
3. n_distinct is an estimate, not necessarily exact.
4. Range interpolation assumes a distribution within buckets.
5. Independent-column assumptions can fail with correlated data.
6. Extended statistics help selected same-table correlations.
7. Join estimates depend on available statistics and assumptions.
8. ANALYZE updates statistics; it does not guarantee perfect estimates.
9. EXPLAIN ANALYZE executes the query.
10. Planner costs are not direct runtime measurements.

The pg_stats and pg_stat_user_tables views expose statistical
metadata. Access to other catalog and monitoring information
depends on PostgreSQL permissions and configuration.
*/
