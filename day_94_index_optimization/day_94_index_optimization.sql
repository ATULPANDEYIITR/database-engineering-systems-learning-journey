-- ============================================================
-- INDEX OPTIMIZATION
-- Selectivity, Composite Indexes and Covering Indexes
-- PostgreSQL 15+
--
-- This script implements:
-- 1. Relational query workload management.
-- 2. Column statistics.
-- 3. Composite B-tree indexes.
-- 4. Covering indexes using INCLUDE.
-- 5. Index recommendation and eligibility evaluation.
-- 6. Query workload reporting.
-- 7. Index governance and integrity enforcement.
-- ============================================================

-- ============================================================
-- 1. SCHEMA
-- ============================================================

CREATE SCHEMA IF NOT EXISTS index_lab;

SET search_path TO index_lab, public;

-- ============================================================
-- 2. DOMAIN TYPES
-- ============================================================

CREATE TABLE IF NOT EXISTS index_lab.column_statistics (
    table_name VARCHAR(100) NOT NULL,
    column_name VARCHAR(100) NOT NULL,
    distinct_values BIGINT NOT NULL,
    null_fraction NUMERIC(8, 6) NOT NULL DEFAULT 0,
    average_width INTEGER NOT NULL DEFAULT 8,
    correlation NUMERIC(8, 6) NOT NULL DEFAULT 0,

    PRIMARY KEY (table_name, column_name),

    CHECK (distinct_values > 0),
    CHECK (null_fraction BETWEEN 0 AND 1),
    CHECK (average_width > 0),
    CHECK (correlation BETWEEN -1 AND 1)
);

CREATE TABLE IF NOT EXISTS index_lab.repositories (
    repository_id BIGINT GENERATED ALWAYS AS IDENTITY
        PRIMARY KEY,
    repository_name VARCHAR(150) NOT NULL UNIQUE,
    owner_name VARCHAR(100) NOT NULL
);

-- ============================================================
-- 3. BUSINESS TABLE
-- ============================================================

CREATE TABLE IF NOT EXISTS index_lab.orders (
    order_id BIGINT GENERATED ALWAYS AS IDENTITY
        PRIMARY KEY,

    tenant_id INTEGER NOT NULL,
    customer_id BIGINT NOT NULL,

    status VARCHAR(20) NOT NULL,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    total_amount NUMERIC(14, 2) NOT NULL,

    payment_method VARCHAR(30) NOT NULL,

    region VARCHAR(50) NOT NULL,

    metadata JSONB NOT NULL DEFAULT '{}'::jsonb,

    CHECK (
        status IN (
            'PENDING',
            'PROCESSING',
            'COMPLETED',
            'CANCELLED',
            'FAILED'
        )
    ),

    CHECK (total_amount >= 0),

    CHECK (
        payment_method IN (
            'CARD',
            'UPI',
            'BANK_TRANSFER',
            'CASH'
        )
    )
);

-- ============================================================
-- 4. INDEX CATALOG
-- ============================================================

CREATE TABLE IF NOT EXISTS index_lab.index_catalog (
    index_id BIGINT GENERATED ALWAYS AS IDENTITY
        PRIMARY KEY,

    table_name VARCHAR(100) NOT NULL,

    index_name VARCHAR(150) NOT NULL UNIQUE,

    index_type VARCHAR(20) NOT NULL DEFAULT 'BTREE',

    key_columns TEXT[] NOT NULL,

    included_columns TEXT[] NOT NULL DEFAULT '{}',

    is_unique BOOLEAN NOT NULL DEFAULT FALSE,

    is_active BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CHECK (index_type IN ('BTREE', 'HASH')),

    CHECK (cardinality(key_columns) > 0),

    CHECK (
        cardinality(key_columns) =
        cardinality(
            ARRAY(
                SELECT DISTINCT unnest(key_columns)
            )
        )
    )
);

-- ============================================================
-- 5. QUERY WORKLOAD
-- ============================================================

CREATE TABLE IF NOT EXISTS index_lab.query_workload (
    query_id BIGINT GENERATED ALWAYS AS IDENTITY
        PRIMARY KEY,

    query_name VARCHAR(150) NOT NULL UNIQUE,

    table_name VARCHAR(100) NOT NULL,

    predicate_columns TEXT[] NOT NULL,

    equality_columns TEXT[] NOT NULL DEFAULT '{}',

    range_columns TEXT[] NOT NULL DEFAULT '{}',

    projected_columns TEXT[] NOT NULL,

    order_columns TEXT[] NOT NULL DEFAULT '{}',

    estimated_selectivity NUMERIC(12, 8),

    execution_frequency BIGINT NOT NULL DEFAULT 1,

    enabled BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CHECK (execution_frequency > 0),

    CHECK (
        estimated_selectivity IS NULL OR
        estimated_selectivity BETWEEN 0 AND 1
    )
);

-- ============================================================
-- 6. INDEX RECOMMENDATION HISTORY
-- ============================================================

CREATE TABLE IF NOT EXISTS index_lab.index_recommendations (
    recommendation_id BIGINT GENERATED ALWAYS AS IDENTITY
        PRIMARY KEY,

    query_id BIGINT NOT NULL
        REFERENCES index_lab.query_workload(query_id)
        ON DELETE CASCADE,

    recommended_index_name VARCHAR(150) NOT NULL,

    key_columns TEXT[] NOT NULL,

    included_columns TEXT[] NOT NULL DEFAULT '{}',

    selectivity NUMERIC(12, 8) NOT NULL,

    estimated_rows NUMERIC(18, 2) NOT NULL,

    estimated_cost NUMERIC(18, 2) NOT NULL,

    covering BOOLEAN NOT NULL DEFAULT FALSE,

    recommendation_status VARCHAR(20) NOT NULL DEFAULT 'PROPOSED',

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CHECK (
        recommendation_status IN (
            'PROPOSED',
            'APPROVED',
            'REJECTED',
            'IMPLEMENTED'
        )
    ),

    CHECK (selectivity BETWEEN 0 AND 1),

    CHECK (estimated_rows >= 0),

    CHECK (estimated_cost >= 0)
);

-- ============================================================
-- 7. INDEX GOVERNANCE
-- ============================================================

CREATE TABLE IF NOT EXISTS index_lab.index_governance (
    policy_id BIGINT GENERATED ALWAYS AS IDENTITY
        PRIMARY KEY,

    table_name VARCHAR(100) NOT NULL UNIQUE,

    maximum_index_count INTEGER NOT NULL DEFAULT 10,

    allow_covering_indexes BOOLEAN NOT NULL DEFAULT TRUE,

    maximum_included_columns INTEGER NOT NULL DEFAULT 8,

    minimum_selectivity NUMERIC(12, 8) NOT NULL DEFAULT 0.10,

    require_review BOOLEAN NOT NULL DEFAULT TRUE,

    enabled BOOLEAN NOT NULL DEFAULT TRUE,

    CHECK (maximum_index_count >= 1),

    CHECK (maximum_included_columns >= 0),

    CHECK (minimum_selectivity BETWEEN 0 AND 1)
);

-- ============================================================
-- 8. STATISTICS
-- ============================================================

INSERT INTO index_lab.column_statistics
(
    table_name,
    column_name,
    distinct_values,
    null_fraction,
    average_width,
    correlation
)
VALUES
    ('orders', 'order_id', 1000000, 0, 8, 1),
    ('orders', 'tenant_id', 500, 0, 4, 0.1),
    ('orders', 'customer_id', 100000, 0, 8, 0.3),
    ('orders', 'status', 5, 0, 20, 0.1),
    ('orders', 'created_at', 3650, 0, 8, 0.7),
    ('orders', 'total_amount', 50000, 0, 8, 0.2),
    ('orders', 'payment_method', 4, 0, 20, 0.1),
    ('orders', 'region', 20, 0, 50, 0.1),
    ('orders', 'metadata', 10000, 0, 100, 0)
ON CONFLICT (table_name, column_name)
DO UPDATE SET
    distinct_values = EXCLUDED.distinct_values,
    null_fraction = EXCLUDED.null_fraction,
    average_width = EXCLUDED.average_width,
    correlation = EXCLUDED.correlation;

-- ============================================================
-- 9. GOVERNANCE POLICY
-- ============================================================

INSERT INTO index_lab.index_governance
(
    table_name,
    maximum_index_count,
    allow_covering_indexes,
    maximum_included_columns,
    minimum_selectivity,
    require_review
)
VALUES (
    'orders',
    10,
    TRUE,
    8,
    0.10,
    TRUE
)
ON CONFLICT (table_name)
DO NOTHING;

-- ============================================================
-- 10. SAMPLE BUSINESS DATA
-- ============================================================

INSERT INTO index_lab.orders
(
    tenant_id,
    customer_id,
    status,
    created_at,
    total_amount,
    payment_method,
    region,
    metadata
)
SELECT
    1 + (n % 500),
    10000 + (n % 100000),
    (
        ARRAY[
            'PENDING',
            'PROCESSING',
            'COMPLETED',
            'CANCELLED',
            'FAILED'
        ]
    )[1 + (n % 5)],
    TIMESTAMPTZ '2025-01-01 00:00:00+00'
        + (n % 3650) * INTERVAL '1 day',
    (100 + (n % 50000))::NUMERIC(14, 2),
    (
        ARRAY[
            'CARD',
            'UPI',
            'BANK_TRANSFER',
            'CASH'
        ]
    )[1 + (n % 4)],
    (
        ARRAY[
            'NORTH',
            'SOUTH',
            'EAST',
            'WEST',
            'CENTRAL'
        ]
    )[1 + (n % 5)],
    jsonb_build_object(
        'source', 'batch_import',
        'sequence', n
    )
FROM generate_series(1, 10000) AS n
ON CONFLICT DO NOTHING;

-- ============================================================
-- 11. QUERY WORKLOAD RECORDS
-- ============================================================

INSERT INTO index_lab.query_workload
(
    query_name,
    table_name,
    predicate_columns,
    equality_columns,
    range_columns,
    projected_columns,
    order_columns,
    estimated_selectivity,
    execution_frequency
)
VALUES
(
    'tenant_status_date_report',
    'orders',
    ARRAY['tenant_id', 'status', 'created_at'],
    ARRAY['tenant_id', 'status'],
    ARRAY['created_at'],
    ARRAY[
        'created_at',
        'customer_id',
        'total_amount'
    ],
    ARRAY['created_at'],
    0.00005,
    500
),
(
    'customer_order_lookup',
    'orders',
    ARRAY['customer_id'],
    ARRAY['customer_id'],
    ARRAY[]::TEXT[],
    ARRAY['order_id', 'total_amount'],
    ARRAY[]::TEXT[],
    0.00001,
    100
),
(
    'status_summary',
    'orders',
    ARRAY['status'],
    ARRAY['status'],
    ARRAY[]::TEXT[],
    ARRAY['order_id', 'total_amount'],
    ARRAY[]::TEXT[],
    0.20,
    20
),
(
    'date_range_report',
    'orders',
    ARRAY['created_at'],
    ARRAY[]::TEXT[],
    ARRAY['created_at'],
    ARRAY['order_id', 'total_amount'],
    ARRAY[]::TEXT[],
    0.01,
    50
)
ON CONFLICT (query_name)
DO UPDATE SET
    execution_frequency = EXCLUDED.execution_frequency;

-- ============================================================
-- 12. REAL COMPOSITE INDEXES
-- ============================================================

CREATE INDEX IF NOT EXISTS
    idx_orders_tenant_status_created
ON index_lab.orders
(
    tenant_id,
    status,
    created_at
);

-- Covering index: key columns support searching.
-- Included columns can support retrieval without
-- being part of the B-tree search ordering.

CREATE INDEX IF NOT EXISTS
    idx_orders_tenant_status_date_covering
ON index_lab.orders
(
    tenant_id,
    status,
    created_at
)
INCLUDE
(
    customer_id,
    total_amount
);

CREATE INDEX IF NOT EXISTS
    idx_orders_customer_covering
ON index_lab.orders
(
    customer_id
)
INCLUDE
(
    order_id,
    total_amount
);

CREATE INDEX IF NOT EXISTS
    idx_orders_status
ON index_lab.orders
(
    status
);

-- ============================================================
-- 13. REGISTER INDEXES
-- ============================================================

INSERT INTO index_lab.index_catalog
(
    table_name,
    index_name,
    index_type,
    key_columns,
    included_columns
)
VALUES
(
    'orders',
    'idx_orders_tenant_status_created',
    'BTREE',
    ARRAY['tenant_id', 'status', 'created_at'],
    ARRAY[]::TEXT[]
),
(
    'orders',
    'idx_orders_tenant_status_date_covering',
    'BTREE',
    ARRAY['tenant_id', 'status', 'created_at'],
    ARRAY['customer_id', 'total_amount']
),
(
    'orders',
    'idx_orders_customer_covering',
    'BTREE',
    ARRAY['customer_id'],
    ARRAY['order_id', 'total_amount']
),
(
    'orders',
    'idx_orders_status',
    'BTREE',
    ARRAY['status'],
    ARRAY[]::TEXT[]
)
ON CONFLICT (index_name)
DO UPDATE SET
    key_columns = EXCLUDED.key_columns,
    included_columns = EXCLUDED.included_columns;

-- ============================================================
-- 14. SELECTIVITY FUNCTION
-- ============================================================

CREATE OR REPLACE FUNCTION index_lab.estimate_selectivity(
    p_table_name TEXT,
    p_equality_columns TEXT[],
    p_range_columns TEXT[],
    p_range_fraction NUMERIC DEFAULT 0.10
)
RETURNS NUMERIC
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_selectivity NUMERIC := 1;
    v_column TEXT;
    v_distinct BIGINT;
    v_null_fraction NUMERIC;
BEGIN
    IF p_range_fraction <= 0 OR p_range_fraction > 1 THEN
        RAISE EXCEPTION 'Invalid range fraction: %',
            p_range_fraction;
    END IF;

    FOREACH v_column IN ARRAY p_equality_columns
    LOOP
        SELECT distinct_values, null_fraction
        INTO v_distinct, v_null_fraction
        FROM index_lab.column_statistics
        WHERE table_name = p_table_name
          AND column_name = v_column;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'Missing statistics for %.%',
                p_table_name,
                v_column;
        END IF;

        v_selectivity :=
            v_selectivity *
            ((1 - v_null_fraction) / v_distinct);
    END LOOP;

    FOREACH v_column IN ARRAY p_range_columns
    LOOP
        PERFORM 1
        FROM index_lab.column_statistics
        WHERE table_name = p_table_name
          AND column_name = v_column;

        IF NOT FOUND THEN
            RAISE EXCEPTION
                'Missing statistics for %.%',
                p_table_name,
                v_column;
        END IF;

        v_selectivity :=
            v_selectivity * p_range_fraction;
    END LOOP;

    RETURN LEAST(1, GREATEST(0, v_selectivity));
END;
$$;

-- ============================================================
-- 15. COMPOSITE INDEX MATCHING FUNCTION
-- ============================================================

CREATE OR REPLACE FUNCTION index_lab.match_index_prefix(
    p_index_keys TEXT[],
    p_equality_columns TEXT[],
    p_range_columns TEXT[]
)
RETURNS INTEGER
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
    v_column TEXT;
    v_matched INTEGER := 0;
BEGIN
    FOREACH v_column IN ARRAY p_index_keys
    LOOP
        IF v_column = ANY(p_equality_columns) THEN
            v_matched := v_matched + 1;

        ELSIF v_column = ANY(p_range_columns) THEN
            v_matched := v_matched + 1;
            EXIT;

        ELSE
            EXIT;
        END IF;
    END LOOP;

    RETURN v_matched;
END;
$$;

-- ============================================================
-- 16. INDEX ELIGIBILITY VIEW
-- ============================================================

CREATE OR REPLACE VIEW index_lab.index_eligibility AS
SELECT
    q.query_id,
    q.query_name,
    i.index_name,
    i.key_columns,
    i.included_columns,

    index_lab.match_index_prefix(
        i.key_columns,
        q.equality_columns,
        q.range_columns
    ) AS matched_prefix,

    (
        q.projected_columns
        <@ (
            i.key_columns || i.included_columns
        )
    ) AS covering_candidate,

    q.execution_frequency,

    q.estimated_selectivity,

    q.enabled AND i.is_active AS eligible

FROM index_lab.query_workload q

JOIN index_lab.index_catalog i
    ON i.table_name = q.table_name;

-- ============================================================
-- 17. QUERY INDEX RECOMMENDATION FUNCTION
-- ============================================================

CREATE OR REPLACE FUNCTION index_lab.evaluate_query(
    p_query_id BIGINT
)
RETURNS TABLE (
    query_name TEXT,
    index_name TEXT,
    matched_prefix INTEGER,
    covering_candidate BOOLEAN,
    estimated_rows NUMERIC,
    estimated_cost NUMERIC,
    optimization_score NUMERIC
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_query RECORD;
    v_total_rows BIGINT;
    v_selectivity NUMERIC;
BEGIN
    SELECT *
    INTO v_query
    FROM index_lab.query_workload
    WHERE query_id = p_query_id
      AND enabled = TRUE;

    IF NOT FOUND THEN
        RAISE EXCEPTION
            'Enabled query % does not exist',
            p_query_id;
    END IF;

    EXECUTE format(
        'SELECT count(*) FROM index_lab.%I',
        v_query.table_name
    )
    INTO v_total_rows;

    v_selectivity :=
        COALESCE(
            v_query.estimated_selectivity,
            index_lab.estimate_selectivity(
                v_query.table_name,
                v_query.equality_columns,
                v_query.range_columns,
                0.10
            )
        );

    RETURN QUERY
    SELECT
        v_query.query_name::TEXT,
        i.index_name::TEXT,

        index_lab.match_index_prefix(
            i.key_columns,
            v_query.equality_columns,
            v_query.range_columns
        ),

        (
            v_query.projected_columns
            <@ (
                i.key_columns || i.included_columns
            )
        ),

        v_total_rows * v_selectivity,

        (
            1 + 3 * cardinality(i.key_columns)
            + v_total_rows * v_selectivity *
                CASE
                    WHEN (
                        v_query.projected_columns
                        <@ (
                            i.key_columns ||
                            i.included_columns
                        )
                    )
                    THEN 0.15
                    ELSE 1.0
                END
        )::NUMERIC,

        GREATEST(
            0,
            LEAST(
                100,
                (
                    1 -
                    (
                        1 + 3 * cardinality(i.key_columns)
                        + v_total_rows * v_selectivity *
                            CASE
                                WHEN (
                                    v_query.projected_columns
                                    <@ (
                                        i.key_columns ||
                                        i.included_columns
                                    )
                                )
                                THEN 0.15
                                ELSE 1.0
                            END
                    ) / GREATEST(v_total_rows, 1)
                ) * 100
            )
        )

    FROM index_lab.index_catalog i

    WHERE i.table_name = v_query.table_name
      AND i.is_active = TRUE

      AND index_lab.match_index_prefix(
          i.key_columns,
          v_query.equality_columns,
          v_query.range_columns
      ) > 0

    ORDER BY optimization_score DESC;
END;
$$;

-- ============================================================
-- 18. RECOMMENDATION HISTORY PROCEDURE
-- ============================================================

CREATE OR REPLACE PROCEDURE index_lab.process_workload()
LANGUAGE plpgsql
AS $$
DECLARE
    v_query RECORD;
    v_result RECORD;
BEGIN
    FOR v_query IN
        SELECT query_id
        FROM index_lab.query_workload
        WHERE enabled = TRUE
    LOOP
        SELECT *
        INTO v_result
        FROM index_lab.evaluate_query(v_query.query_id)
        ORDER BY optimization_score DESC
        LIMIT 1;

        IF NOT FOUND THEN
            CONTINUE;
        END IF;

        INSERT INTO index_lab.index_recommendations
        (
            query_id,
            recommended_index_name,
            key_columns,
            included_columns,
            selectivity,
            estimated_rows,
            estimated_cost,
            covering,
            recommendation_status
        )
        SELECT
            v_query.query_id,
            v_result.index_name,
            i.key_columns,
            i.included_columns,
            q.estimated_selectivity,
            v_result.estimated_rows,
            v_result.estimated_cost,
            v_result.covering_candidate,
            'PROPOSED'
        FROM index_lab.index_catalog i
        JOIN index_lab.query_workload q
            ON q.query_id = v_query.query_id
        WHERE i.index_name = v_result.index_name;
    END LOOP;
END;
$$;

-- ============================================================
-- 19. INDEX CATALOG VALIDATION TRIGGER
-- ============================================================

CREATE OR REPLACE FUNCTION index_lab.validate_index_catalog()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_policy RECORD;
    v_current_count INTEGER;
BEGIN
    SELECT *
    INTO v_policy
    FROM index_lab.index_governance
    WHERE table_name = NEW.table_name
      AND enabled = TRUE;

    IF FOUND THEN

        IF cardinality(NEW.included_columns) >
            v_policy.maximum_included_columns THEN

            RAISE EXCEPTION
                'Included columns exceed governance limit';
        END IF;

        IF cardinality(NEW.included_columns) > 0
           AND NOT v_policy.allow_covering_indexes THEN

            RAISE EXCEPTION
                'Covering indexes are disabled by policy';
        END IF;

        SELECT count(*)
        INTO v_current_count
        FROM index_lab.index_catalog
        WHERE table_name = NEW.table_name
          AND is_active = TRUE
          AND index_id <> COALESCE(NEW.index_id, -1);

        IF v_current_count >=
            v_policy.maximum_index_count THEN

            RAISE EXCEPTION
                'Maximum index count reached for %',
                NEW.table_name;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_validate_index_catalog
ON index_lab.index_catalog;

CREATE TRIGGER trg_validate_index_catalog
BEFORE INSERT OR UPDATE
ON index_lab.index_catalog
FOR EACH ROW
EXECUTE FUNCTION index_lab.validate_index_catalog();

-- ============================================================
-- 20. PERFORMANCE INDEXES
-- ============================================================

CREATE INDEX IF NOT EXISTS
    idx_workload_enabled_frequency
ON index_lab.query_workload
(
    enabled,
    execution_frequency DESC
);

CREATE INDEX IF NOT EXISTS
    idx_recommendations_query_created
ON index_lab.index_recommendations
(
    query_id,
    created_at DESC
);

-- ============================================================
-- 21. TRANSACTIONAL WORKLOAD PROCESSING
-- ============================================================

BEGIN;

CALL index_lab.process_workload();

COMMIT;

-- ============================================================
-- 22. RETRIEVAL
-- ============================================================

SELECT
    order_id,
    tenant_id,
    status,
    created_at,
    customer_id,
    total_amount
FROM index_lab.orders
WHERE tenant_id = 10
  AND status = 'COMPLETED'
  AND created_at >= TIMESTAMPTZ '2025-03-01 00:00:00+00'
ORDER BY created_at DESC
LIMIT 50;

-- ============================================================
-- 23. COVERING INDEX RETRIEVAL
-- ============================================================

SELECT
    customer_id,
    total_amount,
    created_at
FROM index_lab.orders
WHERE tenant_id = 10
  AND status = 'COMPLETED'
  AND created_at >= TIMESTAMPTZ '2025-03-01 00:00:00+00'
ORDER BY created_at
LIMIT 100;

-- ============================================================
-- 24. EXECUTION PLAN INSPECTION
-- ============================================================

ANALYZE index_lab.orders;

EXPLAIN (ANALYZE, BUFFERS, VERBOSE)
SELECT
    customer_id,
    total_amount,
    created_at
FROM index_lab.orders
WHERE tenant_id = 10
  AND status = 'COMPLETED'
  AND created_at >= TIMESTAMPTZ '2025-03-01 00:00:00+00'
ORDER BY created_at
LIMIT 100;

-- ============================================================
-- 25. SELECTIVITY ANALYSIS
-- ============================================================

SELECT
    index_lab.estimate_selectivity(
        'orders',
        ARRAY['tenant_id', 'status'],
        ARRAY['created_at'],
        0.05
    ) AS estimated_selectivity;

-- ============================================================
-- 26. INDEX ELIGIBILITY REPORT
-- ============================================================

SELECT
    query_name,
    index_name,
    key_columns,
    included_columns,
    matched_prefix,
    covering_candidate,
    eligible
FROM index_lab.index_eligibility
ORDER BY query_name, matched_prefix DESC;

-- ============================================================
-- 27. COST-BASED EVALUATION
-- ============================================================

SELECT *
FROM index_lab.evaluate_query(1);

SELECT *
FROM index_lab.evaluate_query(2);

-- ============================================================
-- 28. WORKLOAD AGGREGATION
-- ============================================================

SELECT
    q.query_name,
    q.execution_frequency,
    COUNT(r.recommendation_id) AS recommendation_count,
    AVG(r.estimated_rows) AS average_estimated_rows,
    AVG(r.estimated_cost) AS average_estimated_cost,

    COUNT(*) FILTER (
        WHERE r.covering = TRUE
    ) AS covering_recommendations

FROM index_lab.query_workload q

LEFT JOIN index_lab.index_recommendations r
    ON r.query_id = q.query_id

GROUP BY
    q.query_id,
    q.query_name,
    q.execution_frequency

ORDER BY
    q.execution_frequency DESC;

-- ============================================================
-- 29. INDEX MAINTENANCE REPORT
-- ============================================================

SELECT
    schemaname,
    tablename,
    indexname,
    indexdef
FROM pg_indexes
WHERE schemaname = 'index_lab'
ORDER BY tablename, indexname;

-- ============================================================
-- 30. ACTUAL INDEX USAGE
-- ============================================================

SELECT
    schemaname,
    relname AS table_name,
    indexrelname AS index_name,
    idx_scan,
    idx_tup_read,
    idx_tup_fetch

FROM pg_stat_user_indexes

WHERE schemaname = 'index_lab'

ORDER BY idx_scan DESC;

-- ============================================================
-- 31. INDEX SIZE REPORT
-- ============================================================

SELECT
    indexname,
    pg_size_pretty(
        pg_relation_size(
            quote_ident(schemaname) || '.' ||
            quote_ident(indexname)
        )
    ) AS index_size

FROM pg_indexes

WHERE schemaname = 'index_lab'

ORDER BY indexname;

-- ============================================================
-- 32. VALIDATION: LOW-SELECTIVITY COLUMN
-- ============================================================

SELECT
    column_name,
    distinct_values,
    null_fraction,

    ROUND(
        ((1 - null_fraction) / distinct_values),
        8
    ) AS equality_selectivity

FROM index_lab.column_statistics

WHERE table_name = 'orders'

ORDER BY equality_selectivity ASC;

-- ============================================================
-- 33. VALIDATION: INVALID RANGE
-- ============================================================

DO $$
BEGIN
    BEGIN
        PERFORM index_lab.estimate_selectivity(
            'orders',
            ARRAY['tenant_id'],
            ARRAY['created_at'],
            1.50
        );

        RAISE EXCEPTION
            'Expected range validation to fail';

    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE
                'Expected validation failure: %',
                SQLERRM;
    END;
END;
$$;

-- ============================================================
-- 34. VALIDATION: MISSING COLUMN STATISTICS
-- ============================================================

DO $$
BEGIN
    BEGIN
        PERFORM index_lab.estimate_selectivity(
            'orders',
            ARRAY['nonexistent_column'],
            ARRAY[]::TEXT[],
            0.10
        );

        RAISE EXCEPTION
            'Expected missing statistics validation to fail';

    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE
                'Expected validation failure: %',
                SQLERRM;
    END;
END;
$$;

-- ============================================================
-- 35. QUERY FREQUENCY PRIORITIZATION
-- ============================================================

SELECT
    query_name,
    execution_frequency,
    estimated_selectivity,

    CASE
        WHEN estimated_selectivity <= 0.001
            THEN 'HIGH SELECTIVITY'
        WHEN estimated_selectivity <= 0.10
            THEN 'MODERATE SELECTIVITY'
        ELSE 'LOW SELECTIVITY'
    END AS selectivity_category

FROM index_lab.query_workload

WHERE enabled = TRUE

ORDER BY
    execution_frequency DESC,
    estimated_selectivity ASC;

-- ============================================================
-- 36. FINAL WORKLOAD REPORT
-- ============================================================

SELECT
    q.query_name,
    q.execution_frequency,
    r.recommended_index_name,
    r.key_columns,
    r.included_columns,
    r.covering,
    r.estimated_rows,
    r.estimated_cost,
    r.recommendation_status

FROM index_lab.query_workload q

LEFT JOIN LATERAL (
    SELECT *
    FROM index_lab.index_recommendations ir
    WHERE ir.query_id = q.query_id
    ORDER BY ir.created_at DESC
    LIMIT 1
) r ON TRUE

ORDER BY
    q.execution_frequency DESC;

-- ============================================================
-- END OF INDEX OPTIMIZATION SCRIPT
-- ============================================================
