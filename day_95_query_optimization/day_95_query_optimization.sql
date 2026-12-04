/*
 * QUERY OPTIMIZATION
 * Joins, Predicates, Subqueries and Rewrites
 *
 * PostgreSQL relational optimization laboratory.
 *
 * PostgreSQL version: 15+
 *
 * Includes:
 * - Relational schema and constraints
 * - Table statistics
 * - Primary and foreign keys
 * - B-tree and partial indexes
 * - Predicate optimization
 * - Join algorithms
 * - Subquery transformations
 * - EXISTS and NOT EXISTS
 * - IN and NOT IN NULL behavior
 * - Correlated aggregate rewrites
 * - Common table expressions
 * - Materialization behavior
 * - Query plan inspection
 * - EXPLAIN ANALYZE
 * - Query performance reporting
 * - Transaction handling
 *
 * Run in a dedicated learning database.
 */

BEGIN;

CREATE SCHEMA IF NOT EXISTS query_lab;

SET search_path TO query_lab, public;

-- ==========================================================
-- 1. CLEANUP FOR REPEATABLE EXECUTION
-- ==========================================================

DROP VIEW IF EXISTS customer_order_summary CASCADE;
DROP VIEW IF EXISTS paid_customer_report CASCADE;
DROP VIEW IF EXISTS query_workload_report CASCADE;

DROP FUNCTION IF EXISTS estimate_customer_orders(INTEGER);
DROP FUNCTION IF EXISTS refresh_query_statistics();

DROP PROCEDURE IF EXISTS process_customer_orders(INTEGER);

DROP TABLE IF EXISTS query_execution_log CASCADE;
DROP TABLE IF EXISTS products CASCADE;
DROP TABLE IF EXISTS order_items CASCADE;
DROP TABLE IF EXISTS orders CASCADE;
DROP TABLE IF EXISTS customers CASCADE;

-- ==========================================================
-- 2. RELATIONAL TABLES
-- ==========================================================

CREATE TABLE customers (
    customer_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_name VARCHAR(120) NOT NULL,
    city VARCHAR(80),
    email VARCHAR(200) NOT NULL UNIQUE,
    active BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT customers_name_nonempty
        CHECK (length(trim(customer_name)) > 0)
);

CREATE TABLE products (
    product_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_name VARCHAR(120) NOT NULL,
    category VARCHAR(80) NOT NULL,
    unit_price NUMERIC(12, 2) NOT NULL,

    CONSTRAINT products_price_positive
        CHECK (unit_price >= 0),

    CONSTRAINT products_name_nonempty
        CHECK (length(trim(product_name)) > 0)
);

CREATE TABLE orders (
    order_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id BIGINT NOT NULL,
    order_date TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    order_status VARCHAR(20) NOT NULL,
    total_amount NUMERIC(14, 2) NOT NULL DEFAULT 0,

    CONSTRAINT orders_customer_fk
        FOREIGN KEY (customer_id)
        REFERENCES customers(customer_id)
        ON DELETE RESTRICT,

    CONSTRAINT orders_status_valid
        CHECK (
            order_status IN (
                'PENDING',
                'PAID',
                'CANCELLED',
                'REFUNDED'
            )
        ),

    CONSTRAINT orders_amount_nonnegative
        CHECK (total_amount >= 0)
);

CREATE TABLE order_items (
    order_item_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id BIGINT NOT NULL,
    product_id BIGINT NOT NULL,
    quantity INTEGER NOT NULL,
    unit_price NUMERIC(12, 2) NOT NULL,

    CONSTRAINT order_items_order_fk
        FOREIGN KEY (order_id)
        REFERENCES orders(order_id)
        ON DELETE CASCADE,

    CONSTRAINT order_items_product_fk
        FOREIGN KEY (product_id)
        REFERENCES products(product_id)
        ON DELETE RESTRICT,

    CONSTRAINT order_items_quantity_positive
        CHECK (quantity > 0),

    CONSTRAINT order_items_price_nonnegative
        CHECK (unit_price >= 0)
);

-- Execution observations are separate from business records.
CREATE TABLE query_execution_log (
    log_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    query_name VARCHAR(150) NOT NULL,
    estimated_cost NUMERIC(18, 4),
    actual_duration_ms NUMERIC(18, 4),
    actual_rows BIGINT,
    executed_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT query_log_cost_nonnegative
        CHECK (estimated_cost IS NULL OR estimated_cost >= 0),

    CONSTRAINT query_log_duration_nonnegative
        CHECK (actual_duration_ms IS NULL OR actual_duration_ms >= 0),

    CONSTRAINT query_log_rows_nonnegative
        CHECK (actual_rows IS NULL OR actual_rows >= 0)
);

-- ==========================================================
-- 3. PERFORMANCE-ORIENTED INDEXES
-- ==========================================================

-- Foreign-key columns should generally be indexed when
-- frequently used in joins or parent-row maintenance.
CREATE INDEX idx_orders_customer_id
    ON orders(customer_id);

CREATE INDEX idx_order_items_order_id
    ON order_items(order_id);

CREATE INDEX idx_order_items_product_id
    ON order_items(product_id);

-- Composite index supports customer-specific date retrieval.
CREATE INDEX idx_orders_customer_date
    ON orders(customer_id, order_date DESC);

-- Partial index for frequent paid-order queries.
CREATE INDEX idx_orders_paid_customer
    ON orders(customer_id, order_date DESC)
    WHERE order_status = 'PAID';

-- Product filtering and grouping.
CREATE INDEX idx_products_category_price
    ON products(category, unit_price);

-- ==========================================================
-- 4. SAMPLE DATA
-- ==========================================================

INSERT INTO customers (
    customer_name, city, email, active
)
VALUES
    ('Aarav Sharma', 'Lucknow', 'aarav@example.com', TRUE),
    ('Meera Verma', 'Delhi', 'meera@example.com', TRUE),
    ('Kabir Singh', 'Lucknow', 'kabir@example.com', FALSE),
    ('Anaya Gupta', 'Mumbai', 'anaya@example.com', TRUE),
    ('Ishaan Rao', NULL, 'ishaan@example.com', TRUE),
    ('Diya Mishra', 'Lucknow', 'diya@example.com', TRUE);

INSERT INTO products (
    product_name, category, unit_price
)
VALUES
    ('Laptop', 'Electronics', 65000.00),
    ('Keyboard', 'Accessories', 1500.00),
    ('Monitor', 'Electronics', 12000.00),
    ('Mouse', 'Accessories', 800.00),
    ('Desk', 'Furniture', 9500.00),
    ('Chair', 'Furniture', 6500.00);

INSERT INTO orders (
    customer_id, order_date, order_status, total_amount
)
VALUES
    (1, CURRENT_TIMESTAMP - INTERVAL '10 days', 'PAID', 66500.00),
    (1, CURRENT_TIMESTAMP - INTERVAL '8 days', 'PENDING', 1500.00),
    (2, CURRENT_TIMESTAMP - INTERVAL '7 days', 'PAID', 12000.00),
    (3, CURRENT_TIMESTAMP - INTERVAL '6 days', 'CANCELLED', 800.00),
    (4, CURRENT_TIMESTAMP - INTERVAL '5 days', 'PAID', 9500.00),
    (4, CURRENT_TIMESTAMP - INTERVAL '3 days', 'PAID', 6500.00),
    (6, CURRENT_TIMESTAMP - INTERVAL '2 days', 'REFUNDED', 800.00);

INSERT INTO order_items (
    order_id, product_id, quantity, unit_price
)
VALUES
    (1, 1, 1, 65000.00),
    (1, 2, 1, 1500.00),
    (2, 2, 1, 1500.00),
    (3, 3, 1, 12000.00),
    (4, 4, 1, 800.00),
    (5, 5, 1, 9500.00),
    (6, 6, 1, 6500.00),
    (7, 4, 1, 800.00);

-- ==========================================================
-- 5. ANALYZE AND STATISTICS
-- ==========================================================

ANALYZE customers;
ANALYZE orders;
ANALYZE order_items;
ANALYZE products;

-- Increase statistics targets for frequently filtered columns.
ALTER TABLE customers
    ALTER COLUMN city SET STATISTICS 500;

ALTER TABLE orders
    ALTER COLUMN order_status SET STATISTICS 500;

ALTER TABLE products
    ALTER COLUMN category SET STATISTICS 500;

ANALYZE customers;
ANALYZE orders;
ANALYZE products;

-- Extended statistics can improve estimates for correlated
-- columns. They do not guarantee accurate estimates.
CREATE STATISTICS orders_status_customer_stats
    (dependencies, ndistinct, mcv)
    ON order_status, customer_id
    FROM orders;

ANALYZE orders;

-- ==========================================================
-- 6. PREDICATE OPTIMIZATION
-- ==========================================================

-- Non-sargable expression: applying a function to the
-- indexed column can prevent a normal index condition.
EXPLAIN (COSTS, VERBOSE)
SELECT customer_id, customer_name
FROM customers
WHERE lower(city) = 'lucknow';

-- Equivalent index-friendly range predicate for a
-- case-sensitive city column.
EXPLAIN (COSTS, VERBOSE)
SELECT customer_id, customer_name
FROM customers
WHERE city = 'Lucknow';

-- Avoid unnecessary OR predicates where IN is clearer.
EXPLAIN (COSTS, VERBOSE)
SELECT order_id, customer_id, total_amount
FROM orders
WHERE order_status IN ('PAID', 'PENDING');

-- Range predicate.
EXPLAIN (COSTS, VERBOSE)
SELECT order_id, total_amount
FROM orders
WHERE order_date >= CURRENT_TIMESTAMP - INTERVAL '30 days'
  AND order_status = 'PAID';

-- NULL-aware filtering.
SELECT customer_id, customer_name
FROM customers
WHERE city IS NULL;

-- ==========================================================
-- 7. JOIN OPTIMIZATION
-- ==========================================================

-- Basic inner join.
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT
    c.customer_id,
    c.customer_name,
    o.order_id,
    o.total_amount
FROM customers AS c
INNER JOIN orders AS o
    ON o.customer_id = c.customer_id
WHERE c.city = 'Lucknow'
  AND o.order_status = 'PAID';

-- Filtered relations reduce rows entering the join.
-- PostgreSQL may independently perform this transformation.
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT
    c.customer_id,
    c.customer_name,
    o.order_id,
    o.total_amount
FROM (
    SELECT customer_id, customer_name
    FROM customers
    WHERE city = 'Lucknow'
) AS c
INNER JOIN (
    SELECT customer_id, order_id, total_amount
    FROM orders
    WHERE order_status = 'PAID'
) AS o
    ON o.customer_id = c.customer_id;

-- Three-table join.
EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT
    c.customer_name,
    p.product_name,
    SUM(oi.quantity) AS total_quantity,
    SUM(oi.quantity * oi.unit_price) AS revenue
FROM customers AS c
JOIN orders AS o
    ON o.customer_id = c.customer_id
JOIN order_items AS oi
    ON oi.order_id = o.order_id
JOIN products AS p
    ON p.product_id = oi.product_id
WHERE o.order_status = 'PAID'
GROUP BY
    c.customer_name,
    p.product_name;

-- ==========================================================
-- 8. JOIN ALGORITHM EXPERIMENTS
-- ==========================================================

-- Planner defaults are retained after the experiment.
BEGIN;

SET LOCAL enable_hashjoin = OFF;

EXPLAIN (ANALYZE, BUFFERS)
SELECT
    c.customer_name,
    o.order_id
FROM customers AS c
JOIN orders AS o
    ON c.customer_id = o.customer_id;

ROLLBACK;

BEGIN;

SET LOCAL enable_nestloop = OFF;

EXPLAIN (ANALYZE, BUFFERS)
SELECT
    c.customer_name,
    o.order_id
FROM customers AS c
JOIN orders AS o
    ON c.customer_id = o.customer_id;

ROLLBACK;

-- Merge joins require suitable ordering or sorting.
BEGIN;

SET LOCAL enable_hashjoin = OFF;
SET LOCAL enable_nestloop = OFF;

EXPLAIN (ANALYZE, BUFFERS)
SELECT
    c.customer_name,
    o.order_id
FROM customers AS c
JOIN orders AS o
    ON c.customer_id = o.customer_id;

ROLLBACK;

-- Planner switches are diagnostic tools, not permanent
-- production optimization settings.

-- ==========================================================
-- 9. EXISTS AND SEMI-JOIN REWRITES
-- ==========================================================

-- EXISTS returns each qualifying customer once.
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    c.customer_id,
    c.customer_name
FROM customers AS c
WHERE EXISTS (
    SELECT 1
    FROM orders AS o
    WHERE o.customer_id = c.customer_id
      AND o.order_status = 'PAID'
);

-- Explicit DISTINCT join equivalent.
EXPLAIN (ANALYZE, BUFFERS)
SELECT DISTINCT
    c.customer_id,
    c.customer_name
FROM customers AS c
JOIN orders AS o
    ON o.customer_id = c.customer_id
WHERE o.order_status = 'PAID';

-- EXISTS avoids multiplying outer rows when multiple
-- matching inner records exist.

-- ==========================================================
-- 10. NOT EXISTS AND ANTI-JOIN REWRITES
-- ==========================================================

SELECT
    c.customer_id,
    c.customer_name
FROM customers AS c
WHERE NOT EXISTS (
    SELECT 1
    FROM orders AS o
    WHERE o.customer_id = c.customer_id
);

-- LEFT JOIN anti-join equivalent.
SELECT
    c.customer_id,
    c.customer_name
FROM customers AS c
LEFT JOIN orders AS o
    ON o.customer_id = c.customer_id
WHERE o.order_id IS NULL;

-- NOT IN has different NULL behavior.
-- If the subquery returns NULL, NOT IN can evaluate UNKNOWN.
SELECT
    c.customer_id,
    c.customer_name
FROM customers AS c
WHERE c.customer_id NOT IN (
    SELECT o.customer_id
    FROM orders AS o
    WHERE o.customer_id IS NOT NULL
);

-- ==========================================================
-- 11. IN AND SUBQUERY REWRITES
-- ==========================================================

-- IN subquery.
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    c.customer_id,
    c.customer_name
FROM customers AS c
WHERE c.customer_id IN (
    SELECT o.customer_id
    FROM orders AS o
    WHERE o.order_status = 'PAID'
);

-- JOIN-based form.
SELECT DISTINCT
    c.customer_id,
    c.customer_name
FROM customers AS c
JOIN orders AS o
    ON o.customer_id = c.customer_id
WHERE o.order_status = 'PAID';

-- The DISTINCT operation is important because an ordinary
-- join may duplicate customers with multiple matching orders.

-- ==========================================================
-- 12. CORRELATED SUBQUERY REWRITING
-- ==========================================================

-- Correlated aggregate: the inner query is logically
-- associated with each outer customer.
EXPLAIN (ANALYZE, BUFFERS)
SELECT
    c.customer_id,
    c.customer_name,
    (
        SELECT COALESCE(SUM(o.total_amount), 0)
        FROM orders AS o
        WHERE o.customer_id = c.customer_id
          AND o.order_status = 'PAID'
    ) AS paid_total
FROM customers AS c;

-- Pre-aggregate once and join.
EXPLAIN (ANALYZE, BUFFERS)
WITH customer_totals AS (
    SELECT
        customer_id,
        SUM(total_amount) AS paid_total
    FROM orders
    WHERE order_status = 'PAID'
    GROUP BY customer_id
)
SELECT
    c.customer_id,
    c.customer_name,
    COALESCE(t.paid_total, 0) AS paid_total
FROM customers AS c
LEFT JOIN customer_totals AS t
    ON t.customer_id = c.customer_id;

-- The rewrite is valid because the aggregate is grouped
-- by the correlated key and preserves customers without
-- matching paid orders through LEFT JOIN and COALESCE.

-- ==========================================================
-- 13. COMMON TABLE EXPRESSIONS
-- ==========================================================

-- A CTE defines a named query expression.
EXPLAIN (ANALYZE, BUFFERS)
WITH paid_orders AS (
    SELECT
        order_id,
        customer_id,
        total_amount
    FROM orders
    WHERE order_status = 'PAID'
)
SELECT
    c.customer_name,
    SUM(p.total_amount) AS revenue
FROM customers AS c
JOIN paid_orders AS p
    ON p.customer_id = c.customer_id
GROUP BY c.customer_name;

-- PostgreSQL supports explicit materialization controls.
EXPLAIN (ANALYZE, BUFFERS)
WITH paid_orders AS MATERIALIZED (
    SELECT
        order_id,
        customer_id,
        total_amount
    FROM orders
    WHERE order_status = 'PAID'
)
SELECT COUNT(*)
FROM paid_orders;

-- NOT MATERIALIZED permits optimization across the CTE
-- boundary when PostgreSQL can safely inline it.
EXPLAIN (ANALYZE, BUFFERS)
WITH paid_orders AS NOT MATERIALIZED (
    SELECT
        order_id,
        customer_id,
        total_amount
    FROM orders
    WHERE order_status = 'PAID'
)
SELECT
    customer_id,
    SUM(total_amount)
FROM paid_orders
GROUP BY customer_id;

-- ==========================================================
-- 14. QUERY VIEWS
-- ==========================================================

CREATE VIEW customer_order_summary AS
SELECT
    c.customer_id,
    c.customer_name,
    COUNT(o.order_id) AS total_orders,
    COALESCE(SUM(o.total_amount), 0) AS total_value,
    COUNT(*) FILTER (
        WHERE o.order_status = 'PAID'
    ) AS paid_order_count
FROM customers AS c
LEFT JOIN orders AS o
    ON o.customer_id = c.customer_id
GROUP BY
    c.customer_id,
    c.customer_name;

CREATE VIEW paid_customer_report AS
SELECT
    c.customer_id,
    c.customer_name,
    c.city,
    SUM(o.total_amount) AS paid_revenue
FROM customers AS c
JOIN orders AS o
    ON o.customer_id = c.customer_id
WHERE o.order_status = 'PAID'
GROUP BY
    c.customer_id,
    c.customer_name,
    c.city;

-- ==========================================================
-- 15. QUERY OPTIMIZATION FUNCTIONS
-- ==========================================================

-- Estimate the number of orders for a customer.
CREATE FUNCTION estimate_customer_orders(
    p_customer_id INTEGER
)
RETURNS BIGINT
LANGUAGE SQL
STABLE
AS $$
    SELECT COUNT(*)
    FROM orders
    WHERE customer_id = p_customer_id;
$$;

-- Statistics maintenance.
CREATE FUNCTION refresh_query_statistics()
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    ANALYZE customers;
    ANALYZE orders;
    ANALYZE order_items;
    ANALYZE products;
END;
$$;

-- ==========================================================
-- 16. TRANSACTIONAL WORKFLOW
-- ==========================================================

CREATE PROCEDURE process_customer_orders(
    p_customer_id INTEGER
)
LANGUAGE plpgsql
AS $$
DECLARE
    affected_rows INTEGER;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM customers
        WHERE customer_id = p_customer_id
    ) THEN
        RAISE EXCEPTION
            'Customer % does not exist',
            p_customer_id;
    END IF;

    -- Update only qualifying rows.
    UPDATE orders
    SET order_status = 'PAID'
    WHERE customer_id = p_customer_id
      AND order_status = 'PENDING';

    GET DIAGNOSTICS affected_rows = ROW_COUNT;

    RAISE NOTICE
        'Customer %, orders updated: %',
        p_customer_id,
        affected_rows;
END;
$$;

-- A separate transaction makes the state change atomic.
BEGIN;

CALL process_customer_orders(1);

COMMIT;

-- ==========================================================
-- 17. QUERY WORKLOAD REPORTING
-- ==========================================================

CREATE VIEW query_workload_report AS
SELECT
    query_name,
    COUNT(*) AS execution_count,
    ROUND(AVG(actual_duration_ms), 3) AS avg_duration_ms,
    ROUND(MAX(actual_duration_ms), 3) AS max_duration_ms,
    ROUND(AVG(actual_rows), 2) AS avg_rows,
    ROUND(AVG(estimated_cost), 2) AS avg_estimated_cost
FROM query_execution_log
GROUP BY query_name;

INSERT INTO query_execution_log (
    query_name,
    estimated_cost,
    actual_duration_ms,
    actual_rows
)
VALUES
    ('customer_paid_orders', 25.50, 1.25, 3),
    ('customer_paid_orders', 24.10, 1.12, 3),
    ('correlated_customer_total', 80.00, 4.80, 6),
    ('grouped_customer_total', 30.00, 1.90, 6);

-- ==========================================================
-- 18. REPORTING AND AGGREGATION QUERIES
-- ==========================================================

-- Customer summary.
SELECT *
FROM customer_order_summary
ORDER BY total_value DESC;

-- Paid revenue by city.
SELECT
    COALESCE(city, 'UNKNOWN') AS city,
    COUNT(*) AS customers,
    SUM(paid_revenue) AS total_revenue
FROM paid_customer_report
GROUP BY city
ORDER BY total_revenue DESC;

-- Products generating the highest revenue.
SELECT
    p.category,
    p.product_name,
    SUM(oi.quantity) AS units_sold,
    SUM(oi.quantity * oi.unit_price) AS revenue
FROM products AS p
JOIN order_items AS oi
    ON oi.product_id = p.product_id
JOIN orders AS o
    ON o.order_id = oi.order_id
WHERE o.order_status = 'PAID'
GROUP BY
    p.category,
    p.product_name
ORDER BY revenue DESC;

-- Query workload performance.
SELECT *
FROM query_workload_report
ORDER BY avg_duration_ms DESC NULLS LAST;

-- ==========================================================
-- 19. VALIDATION AND FAILURE CASES
-- ==========================================================

-- A missing customer reference must fail because of the
-- foreign-key constraint. Execute separately to observe:
--
-- INSERT INTO orders(customer_id, order_status, total_amount)
-- VALUES (999999, 'PAID', 100.00);

-- A negative quantity must fail because of CHECK.
--
-- INSERT INTO order_items(order_id, product_id, quantity, unit_price)
-- VALUES (1, 1, -1, 100.00);

-- Duplicate customer email must fail because of UNIQUE.
--
-- INSERT INTO customers(customer_name, email)
-- VALUES ('Duplicate', 'aarav@example.com');

-- Demonstrate a valid empty-result query.
SELECT *
FROM orders
WHERE order_status = 'NONEXISTENT';

-- Demonstrate NULL-safe anti-join behavior.
SELECT
    c.customer_id,
    c.customer_name
FROM customers AS c
WHERE NOT EXISTS (
    SELECT 1
    FROM orders AS o
    WHERE o.customer_id = c.customer_id
      AND o.order_status = 'PAID'
);

-- ==========================================================
-- 20. OPTIMIZATION DIAGNOSTICS
-- ==========================================================

-- Estimated and actual rows, loops, timing, and buffer use
-- help diagnose estimation and execution differences.
EXPLAIN (
    ANALYZE,
    BUFFERS,
    VERBOSE,
    SETTINGS,
    SUMMARY
)
SELECT
    c.customer_name,
    SUM(o.total_amount) AS paid_total
FROM customers AS c
JOIN orders AS o
    ON o.customer_id = c.customer_id
WHERE c.active = TRUE
  AND o.order_status = 'PAID'
GROUP BY c.customer_name;

-- Inspect indexes.
SELECT
    schemaname,
    tablename,
    indexname,
    indexdef
FROM pg_indexes
WHERE schemaname = 'query_lab'
ORDER BY tablename, indexname;

-- Inspect relation statistics.
SELECT
    schemaname,
    relname,
    n_live_tup,
    n_dead_tup,
    last_analyze,
    last_autoanalyze
FROM pg_stat_user_tables
WHERE schemaname = 'query_lab'
ORDER BY relname;

-- Inspect planner statistics.
SELECT
    tablename,
    attname,
    null_frac,
    n_distinct,
    most_common_vals
FROM pg_stats
WHERE schemaname = 'query_lab'
ORDER BY tablename, attname;

-- ==========================================================
-- 21. FINAL VALIDATION
-- ==========================================================

DO $$
DECLARE
    customer_count BIGINT;
    order_count BIGINT;
    paid_count BIGINT;
BEGIN
    SELECT COUNT(*) INTO customer_count
    FROM customers;

    SELECT COUNT(*) INTO order_count
    FROM orders;

    SELECT COUNT(*) INTO paid_count
    FROM orders
    WHERE order_status = 'PAID';

    IF customer_count <> 6 THEN
        RAISE EXCEPTION 'Unexpected customer count';
    END IF;

    IF order_count <> 7 THEN
        RAISE EXCEPTION 'Unexpected order count';
    END IF;

    IF paid_count <> 4 THEN
        RAISE EXCEPTION 'Unexpected paid-order count';
    END IF;

    RAISE NOTICE
        'Validation passed: customers=%, orders=%, paid_orders=%',
        customer_count,
        order_count,
        paid_count;
END;
$$;

COMMIT;
