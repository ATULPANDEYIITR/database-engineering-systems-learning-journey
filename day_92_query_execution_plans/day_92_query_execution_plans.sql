/*
 * READING QUERY EXECUTION PLANS
 *
 * PostgreSQL execution-plan repository and diagnostic system.
 *
 * PostgreSQL: 15+
 *
 * Features:
 * - Execution-plan snapshot management
 * - Repository and query identification
 * - JSONB plan storage
 * - Recursive execution-node extraction
 * - Estimated versus actual row analysis
 * - Scan and join classification
 * - Buffer and temporary I/O diagnostics
 * - Cost and execution-time comparison
 * - Cardinality estimation warnings
 * - Disk-spill detection
 * - Diagnostic reporting
 * - Snapshot comparison
 * - Transaction-safe ingestion
 *
 * This script analyzes plans supplied by EXPLAIN (FORMAT JSON).
 * It does not execute arbitrary SQL submitted by users.
 */

BEGIN;

CREATE SCHEMA IF NOT EXISTS query_plan_lab;

SET search_path TO query_plan_lab, public;

CREATE TABLE IF NOT EXISTS repositories (
    repository_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repository_name TEXT NOT NULL UNIQUE,
    owner_name TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT repository_name_valid
        CHECK (
            repository_name ~ '^[A-Za-z0-9_.-]{1,100}$'
        )
);

CREATE TABLE IF NOT EXISTS database_queries (
    query_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    repository_id BIGINT NOT NULL
        REFERENCES repositories(repository_id)
        ON DELETE CASCADE,

    query_name TEXT NOT NULL,
    query_fingerprint TEXT NOT NULL,
    query_text TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT query_fingerprint_valid
        CHECK (length(query_fingerprint) BETWEEN 1 AND 128),

    CONSTRAINT unique_query_fingerprint
        UNIQUE (repository_id, query_fingerprint)
);

CREATE TABLE IF NOT EXISTS plan_snapshots (
    snapshot_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    query_id BIGINT NOT NULL
        REFERENCES database_queries(query_id)
        ON DELETE CASCADE,

    plan_format TEXT NOT NULL DEFAULT 'JSON',
    plan_document JSONB NOT NULL,

    planning_time_ms NUMERIC(14,4),
    execution_time_ms NUMERIC(14,4),

    total_cost NUMERIC(20,4) NOT NULL,
    estimated_rows NUMERIC(20,4) NOT NULL,

    captured_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT plan_format_valid
        CHECK (plan_format = 'JSON'),

    CONSTRAINT plan_metrics_valid
        CHECK (
            total_cost >= 0
            AND estimated_rows >= 0
            AND (
                planning_time_ms IS NULL
                OR planning_time_ms >= 0
            )
            AND (
                execution_time_ms IS NULL
                OR execution_time_ms >= 0
            )
        ),

    CONSTRAINT plan_document_valid
        CHECK (
            jsonb_typeof(plan_document) IN ('object', 'array')
        )
);

CREATE TABLE IF NOT EXISTS plan_nodes (
    node_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    snapshot_id BIGINT NOT NULL
        REFERENCES plan_snapshots(snapshot_id)
        ON DELETE CASCADE,

    parent_node_id BIGINT,

    node_path TEXT NOT NULL,
    node_type TEXT NOT NULL,
    relation_name TEXT,
    index_name TEXT,

    startup_cost NUMERIC(20,4) NOT NULL DEFAULT 0,
    total_cost NUMERIC(20,4) NOT NULL DEFAULT 0,
    estimated_rows NUMERIC(20,4) NOT NULL DEFAULT 0,

    actual_rows NUMERIC(20,4),
    actual_loops NUMERIC(20,4),
    actual_time_ms NUMERIC(20,4),

    shared_hit_blocks BIGINT NOT NULL DEFAULT 0,
    shared_read_blocks BIGINT NOT NULL DEFAULT 0,
    temp_read_blocks BIGINT NOT NULL DEFAULT 0,
    temp_written_blocks BIGINT NOT NULL DEFAULT 0,

    sort_method TEXT,
    sort_space_type TEXT,

    join_type TEXT,
    filter_condition TEXT,
    index_condition TEXT,

    CONSTRAINT unique_snapshot_node_path
        UNIQUE (snapshot_id, node_path),

    CONSTRAINT node_cost_valid
        CHECK (
            startup_cost >= 0
            AND total_cost >= 0
            AND estimated_rows >= 0
        ),

    CONSTRAINT actual_metrics_valid
        CHECK (
            (actual_rows IS NULL OR actual_rows >= 0)
            AND (actual_loops IS NULL OR actual_loops >= 0)
            AND (actual_time_ms IS NULL OR actual_time_ms >= 0)
            AND (actual_rows IS NULL OR actual_loops IS NOT NULL)
        ),

    CONSTRAINT buffer_metrics_valid
        CHECK (
            shared_hit_blocks >= 0
            AND shared_read_blocks >= 0
            AND temp_read_blocks >= 0
            AND temp_written_blocks >= 0
        ),

    CONSTRAINT node_parent_fk
        FOREIGN KEY (parent_node_id)
        REFERENCES plan_nodes(node_id)
        ON DELETE CASCADE
);

CREATE TABLE IF NOT EXISTS analysis_findings (
    finding_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    snapshot_id BIGINT NOT NULL
        REFERENCES plan_snapshots(snapshot_id)
        ON DELETE CASCADE,

    node_id BIGINT
        REFERENCES plan_nodes(node_id)
        ON DELETE CASCADE,

    severity TEXT NOT NULL,
    category TEXT NOT NULL,
    finding_message TEXT NOT NULL,

    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),

    CONSTRAINT finding_severity_valid
        CHECK (
            severity IN ('INFO', 'WARNING', 'CRITICAL')
        )
);

CREATE INDEX IF NOT EXISTS idx_queries_repository
    ON database_queries(repository_id);

CREATE INDEX IF NOT EXISTS idx_snapshots_query_time
    ON plan_snapshots(query_id, captured_at DESC);

CREATE INDEX IF NOT EXISTS idx_plan_nodes_snapshot
    ON plan_nodes(snapshot_id);

CREATE INDEX IF NOT EXISTS idx_plan_nodes_type
    ON plan_nodes(node_type);

CREATE INDEX IF NOT EXISTS idx_plan_nodes_relation
    ON plan_nodes(relation_name)
    WHERE relation_name IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_findings_severity
    ON analysis_findings(snapshot_id, severity);

CREATE INDEX IF NOT EXISTS idx_plan_document_gin
    ON plan_snapshots USING GIN(plan_document jsonb_path_ops);


/*
 * Ingest a PostgreSQL EXPLAIN JSON document.
 *
 * Recursive JSON traversal extracts the execution tree.
 * Paths identify parent-child relationships.
 *
 * The document is stored before nodes are inserted.
 * The entire function executes in the caller's transaction.
 */

CREATE OR REPLACE FUNCTION ingest_execution_plan(
    p_query_id BIGINT,
    p_plan JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_snapshot_id BIGINT;
    v_root JSONB;
    v_planning_time NUMERIC(14,4);
    v_execution_time NUMERIC(14,4);
    v_total_cost NUMERIC(20,4);
    v_estimated_rows NUMERIC(20,4);
BEGIN
    IF p_plan IS NULL THEN
        RAISE EXCEPTION 'Execution plan cannot be NULL';
    END IF;

    IF jsonb_typeof(p_plan) = 'array' THEN
        IF jsonb_array_length(p_plan) <> 1 THEN
            RAISE EXCEPTION
                'Expected a single EXPLAIN JSON document';
        END IF;

        p_plan := p_plan -> 0;
    END IF;

    IF jsonb_typeof(p_plan) <> 'object' THEN
        RAISE EXCEPTION 'Invalid execution plan document';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM database_queries
        WHERE query_id = p_query_id
    ) THEN
        RAISE EXCEPTION 'Unknown query ID: %', p_query_id;
    END IF;

    v_root := p_plan -> 'Plan';

    IF v_root IS NULL
       OR jsonb_typeof(v_root) <> 'object'
       OR NOT (v_root ? 'Node Type')
    THEN
        RAISE EXCEPTION 'Missing valid root Plan node';
    END IF;

    IF jsonb_typeof(
        COALESCE(v_root -> 'Plans', '[]'::JSONB)
    ) <> 'array' THEN
        RAISE EXCEPTION 'Root Plans must be an array';
    END IF;

    v_planning_time :=
        NULLIF(p_plan ->> 'Planning Time', '')::NUMERIC;

    v_execution_time :=
        NULLIF(p_plan ->> 'Execution Time', '')::NUMERIC;

    v_total_cost :=
        COALESCE(
            NULLIF(v_root ->> 'Total Cost', '')::NUMERIC,
            0
        );

    v_estimated_rows :=
        COALESCE(
            NULLIF(v_root ->> 'Plan Rows', '')::NUMERIC,
            0
        );

    IF v_total_cost < 0 OR v_estimated_rows < 0 THEN
        RAISE EXCEPTION 'Negative estimated plan metrics';
    END IF;

    INSERT INTO plan_snapshots (
        query_id,
        plan_document,
        planning_time_ms,
        execution_time_ms,
        total_cost,
        estimated_rows
    )
    VALUES (
        p_query_id,
        p_plan,
        v_planning_time,
        v_execution_time,
        v_total_cost,
        v_estimated_rows
    )
    RETURNING snapshot_id INTO v_snapshot_id;

    WITH RECURSIVE execution_tree AS (
        SELECT
            v_root AS node_data,
            NULL::TEXT AS parent_path,
            '0'::TEXT AS node_path,
            0 AS depth

        UNION ALL

        SELECT
            child.value,
            parent.node_path,
            parent.node_path || '.' ||
                child.ordinality::TEXT,
            parent.depth + 1

        FROM execution_tree parent

        CROSS JOIN LATERAL
            jsonb_array_elements(
                COALESCE(
                    parent.node_data -> 'Plans',
                    '[]'::JSONB
                )
            ) WITH ORDINALITY AS child(value, ordinality)

        WHERE parent.depth < 200
    )
    INSERT INTO plan_nodes (
        snapshot_id,
        parent_node_id,
        node_path,
        node_type,
        relation_name,
        index_name,
        startup_cost,
        total_cost,
        estimated_rows,
        actual_rows,
        actual_loops,
        actual_time_ms,
        shared_hit_blocks,
        shared_read_blocks,
        temp_read_blocks,
        temp_written_blocks,
        sort_method,
        sort_space_type,
        join_type,
        filter_condition,
        index_condition
    )
    SELECT
        v_snapshot_id,
        NULL,
        node_path,
        node_data ->> 'Node Type',
        node_data ->> 'Relation Name',
        node_data ->> 'Index Name',

        COALESCE(
            NULLIF(node_data ->> 'Startup Cost', '')::NUMERIC,
            0
        ),

        COALESCE(
            NULLIF(node_data ->> 'Total Cost', '')::NUMERIC,
            0
        ),

        COALESCE(
            NULLIF(node_data ->> 'Plan Rows', '')::NUMERIC,
            0
        ),

        NULLIF(node_data ->> 'Actual Rows', '')::NUMERIC,
        NULLIF(node_data ->> 'Actual Loops', '')::NUMERIC,
        NULLIF(node_data ->> 'Actual Total Time', '')::NUMERIC,

        COALESCE(
            NULLIF(node_data ->> 'Shared Hit Blocks', '')::BIGINT,
            0
        ),

        COALESCE(
            NULLIF(node_data ->> 'Shared Read Blocks', '')::BIGINT,
            0
        ),

        COALESCE(
            NULLIF(node_data ->> 'Temp Read Blocks', '')::BIGINT,
            0
        ),

        COALESCE(
            NULLIF(node_data ->> 'Temp Written Blocks', '')::BIGINT,
            0
        ),

        node_data ->> 'Sort Method',
        node_data ->> 'Sort Space Type',
        node_data ->> 'Join Type',
        node_data ->> 'Filter',
        node_data ->> 'Index Cond'

    FROM execution_tree
    ORDER BY depth, node_path;

    -- Resolve parent references after all nodes have been inserted.
    UPDATE plan_nodes child
    SET parent_node_id = parent.node_id
    FROM plan_nodes parent
    WHERE child.snapshot_id = v_snapshot_id
      AND parent.snapshot_id = v_snapshot_id
      AND child.node_path <> '0'
      AND child.node_path =
          parent.node_path || '.' ||
          split_part(
              child.node_path,
              '.',
              array_length(
                  string_to_array(child.node_path, '.'),
                  1
              )
          )
      AND parent.node_path = regexp_replace(
          child.node_path,
          '\.[^.]+$',
          ''
      );

    RETURN v_snapshot_id;
END;
$$;


/*
 * Analyze one stored snapshot.
 *
 * Findings are stored separately from the original plan.
 * The original EXPLAIN document remains unchanged.
 */

CREATE OR REPLACE PROCEDURE analyze_plan_snapshot(
    p_snapshot_id BIGINT,
    p_cardinality_threshold NUMERIC DEFAULT 10,
    p_large_scan_threshold NUMERIC DEFAULT 1000
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_node RECORD;
    v_error NUMERIC;
BEGIN
    IF p_cardinality_threshold <= 1 THEN
        RAISE EXCEPTION
            'Cardinality threshold must exceed 1';
    END IF;

    IF p_large_scan_threshold < 0 THEN
        RAISE EXCEPTION
            'Scan threshold cannot be negative';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM plan_snapshots
        WHERE snapshot_id = p_snapshot_id
    ) THEN
        RAISE EXCEPTION
            'Snapshot not found: %', p_snapshot_id;
    END IF;

    DELETE FROM analysis_findings
    WHERE snapshot_id = p_snapshot_id;

    FOR v_node IN
        SELECT *
        FROM plan_nodes
        WHERE snapshot_id = p_snapshot_id
        ORDER BY node_id
    LOOP
        IF v_node.node_type = 'Seq Scan' THEN
            INSERT INTO analysis_findings (
                snapshot_id,
                node_id,
                severity,
                category,
                finding_message
            )
            VALUES (
                p_snapshot_id,
                v_node.node_id,
                CASE
                    WHEN v_node.estimated_rows >
                         p_large_scan_threshold
                    THEN 'WARNING'
                    ELSE 'INFO'
                END,
                'SEQUENTIAL_SCAN',
                'Sequential scan detected. Evaluate table size, '
                || 'predicate selectivity and index usefulness.'
            );
        END IF;

        IF v_node.node_type IN (
            'Index Scan',
            'Index Only Scan',
            'Bitmap Index Scan'
        ) THEN
            INSERT INTO analysis_findings (
                snapshot_id,
                node_id,
                severity,
                category,
                finding_message
            )
            VALUES (
                p_snapshot_id,
                v_node.node_id,
                'INFO',
                'INDEX_ACCESS',
                'Index-based access operation detected.'
            );
        END IF;

        IF v_node.node_type IN (
            'Nested Loop',
            'Hash Join',
            'Merge Join'
        ) THEN
            INSERT INTO analysis_findings (
                snapshot_id,
                node_id,
                severity,
                category,
                finding_message
            )
            VALUES (
                p_snapshot_id,
                v_node.node_id,
                'INFO',
                'JOIN_ALGORITHM',
                'Selected join algorithm: ' || v_node.node_type
            );
        END IF;

        IF v_node.actual_rows IS NOT NULL THEN
            IF v_node.estimated_rows = 0
               AND v_node.actual_rows > 0
            THEN
                v_error := NULL;
            ELSIF v_node.actual_rows = 0
                  AND v_node.estimated_rows > 0
            THEN
                v_error := NULL;
            ELSIF v_node.estimated_rows = 0
                  AND v_node.actual_rows = 0
            THEN
                v_error := 1;
            ELSE
                v_error := GREATEST(
                    v_node.estimated_rows / v_node.actual_rows,
                    v_node.actual_rows / v_node.estimated_rows
                );
            END IF;

            IF (
                v_error IS NULL
                OR v_error >= p_cardinality_threshold
            ) THEN
                INSERT INTO analysis_findings (
                    snapshot_id,
                    node_id,
                    severity,
                    category,
                    finding_message
                )
                VALUES (
                    p_snapshot_id,
                    v_node.node_id,
                    'CRITICAL',
                    'CARDINALITY_MISMATCH',
                    'Estimated rows: '
                    || v_node.estimated_rows
                    || ', actual rows per loop: '
                    || v_node.actual_rows
                    || '. Investigate statistics, skew and predicates.'
                );
            END IF;
        END IF;

        IF v_node.temp_written_blocks > 0
           OR v_node.sort_space_type = 'Disk'
        THEN
            INSERT INTO analysis_findings (
                snapshot_id,
                node_id,
                severity,
                category,
                finding_message
            )
            VALUES (
                p_snapshot_id,
                v_node.node_id,
                'WARNING',
                'DISK_SPILL',
                'Temporary disk activity detected. '
                || 'Investigate sort/hash memory pressure.'
            );
        END IF;

        IF v_node.shared_read_blocks > 0 THEN
            INSERT INTO analysis_findings (
                snapshot_id,
                node_id,
                severity,
                category,
                finding_message
            )
            VALUES (
                p_snapshot_id,
                v_node.node_id,
                'INFO',
                'PHYSICAL_READS',
                'Shared blocks read: '
                || v_node.shared_read_blocks
            );
        END IF;

        IF v_node.node_type IN ('Sort', 'Incremental Sort') THEN
            INSERT INTO analysis_findings (
                snapshot_id,
                node_id,
                severity,
                category,
                finding_message
            )
            VALUES (
                p_snapshot_id,
                v_node.node_id,
                'INFO',
                'SORT_OPERATION',
                'Sort method: '
                || COALESCE(v_node.sort_method, 'Not reported')
            );
        END IF;
    END LOOP;
END;
$$;


/*
 * Reporting view: individual execution nodes and parent relationships.
 */

CREATE OR REPLACE VIEW execution_plan_tree AS
SELECT
    s.snapshot_id,
    q.query_name,
    n.node_id,
    n.parent_node_id,
    n.node_path,
    n.node_type,
    n.relation_name,
    n.index_name,
    n.startup_cost,
    n.total_cost,
    n.estimated_rows,
    n.actual_rows,
    n.actual_loops,
    n.actual_time_ms,
    n.shared_hit_blocks,
    n.shared_read_blocks,
    n.temp_written_blocks
FROM plan_nodes n
JOIN plan_snapshots s
    ON s.snapshot_id = n.snapshot_id
JOIN database_queries q
    ON q.query_id = s.query_id;


/*
 * Query 1: Retrieve snapshots for one query.
 */

CREATE OR REPLACE VIEW query_plan_history AS
SELECT
    r.repository_name,
    q.query_name,
    q.query_fingerprint,
    s.snapshot_id,
    s.total_cost,
    s.estimated_rows,
    s.planning_time_ms,
    s.execution_time_ms,
    s.captured_at
FROM repositories r
JOIN database_queries q
    ON q.repository_id = r.repository_id
JOIN plan_snapshots s
    ON s.query_id = q.query_id;


/*
 * Query 2: Cardinality-estimation evaluation.
 *
 * Actual Rows is interpreted as rows per loop.
 * The loop count is reported separately.
 */

CREATE OR REPLACE VIEW cardinality_evaluation AS
SELECT
    snapshot_id,
    node_id,
    node_type,
    relation_name,
    estimated_rows,
    actual_rows,
    actual_loops,

    CASE
        WHEN actual_rows IS NULL THEN NULL
        WHEN estimated_rows = 0 AND actual_rows = 0 THEN 1
        WHEN estimated_rows = 0 OR actual_rows = 0 THEN NULL
        ELSE GREATEST(
            estimated_rows / actual_rows,
            actual_rows / estimated_rows
        )
    END AS estimation_error_factor,

    CASE
        WHEN actual_rows IS NULL THEN 'NOT_AVAILABLE'
        WHEN estimated_rows = 0 AND actual_rows > 0
            THEN 'UNDER_ESTIMATION'
        WHEN actual_rows = 0 AND estimated_rows > 0
            THEN 'OVER_ESTIMATION'
        WHEN estimated_rows = 0 AND actual_rows = 0
            THEN 'ACCURATE'
        WHEN actual_rows > estimated_rows
            THEN 'UNDER_ESTIMATION'
        WHEN actual_rows < estimated_rows
            THEN 'OVER_ESTIMATION'
        ELSE 'ACCURATE'
    END AS estimation_direction

FROM plan_nodes;


/*
 * Query 3: Aggregate node diagnostics.
 */

CREATE OR REPLACE VIEW snapshot_node_summary AS
SELECT
    snapshot_id,
    COUNT(*) AS total_nodes,
    COUNT(*) FILTER (
        WHERE node_type = 'Seq Scan'
    ) AS sequential_scans,
    COUNT(*) FILTER (
        WHERE node_type IN ('Index Scan', 'Index Only Scan')
    ) AS index_scans,
    COUNT(*) FILTER (
        WHERE node_type IN (
            'Nested Loop',
            'Hash Join',
            'Merge Join'
        )
    ) AS join_nodes,
    SUM(shared_hit_blocks) AS total_shared_hits,
    SUM(shared_read_blocks) AS total_shared_reads,
    SUM(temp_written_blocks) AS total_temp_writes,
    COUNT(*) FILTER (
        WHERE sort_space_type = 'Disk'
    ) AS disk_sorts
FROM plan_nodes
GROUP BY snapshot_id;


/*
 * Query 4: Snapshot performance comparison.
 */

CREATE OR REPLACE FUNCTION compare_plan_snapshots(
    p_baseline BIGINT,
    p_candidate BIGINT
)
RETURNS TABLE (
    metric TEXT,
    baseline_value NUMERIC,
    candidate_value NUMERIC,
    difference NUMERIC,
    percentage_change NUMERIC
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_base plan_snapshots%ROWTYPE;
    v_candidate plan_snapshots%ROWTYPE;
BEGIN
    SELECT *
    INTO v_base
    FROM plan_snapshots
    WHERE snapshot_id = p_baseline;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Baseline snapshot not found';
    END IF;

    SELECT *
    INTO v_candidate
    FROM plan_snapshots
    WHERE snapshot_id = p_candidate;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Candidate snapshot not found';
    END IF;

    IF v_base.query_id <> v_candidate.query_id THEN
        RAISE EXCEPTION
            'Snapshots must belong to the same query';
    END IF;

    RETURN QUERY
    SELECT
        'TOTAL_COST'::TEXT,
        v_base.total_cost,
        v_candidate.total_cost,
        v_candidate.total_cost - v_base.total_cost,
        CASE
            WHEN v_base.total_cost = 0 THEN NULL
            ELSE (
                (v_candidate.total_cost - v_base.total_cost)
                / v_base.total_cost
            ) * 100
        END;

    RETURN QUERY
    SELECT
        'EXECUTION_TIME_MS'::TEXT,
        v_base.execution_time_ms,
        v_candidate.execution_time_ms,
        v_candidate.execution_time_ms - v_base.execution_time_ms,
        CASE
            WHEN v_base.execution_time_ms IS NULL
                 OR v_base.execution_time_ms = 0
                 OR v_candidate.execution_time_ms IS NULL
            THEN NULL
            ELSE (
                (
                    v_candidate.execution_time_ms
                    - v_base.execution_time_ms
                ) / v_base.execution_time_ms
            ) * 100
        END;
END;
$$;


/*
 * Query 5: Find critical diagnostic findings.
 */

CREATE OR REPLACE VIEW critical_plan_findings AS
SELECT
    r.repository_name,
    q.query_name,
    f.snapshot_id,
    f.node_id,
    n.node_type,
    n.relation_name,
    f.category,
    f.finding_message,
    f.created_at
FROM analysis_findings f
JOIN plan_snapshots s
    ON s.snapshot_id = f.snapshot_id
JOIN database_queries q
    ON q.query_id = s.query_id
JOIN repositories r
    ON r.repository_id = q.repository_id
LEFT JOIN plan_nodes n
    ON n.node_id = f.node_id
WHERE f.severity = 'CRITICAL';


/*
 * Seed a realistic repository and query.
 */

INSERT INTO repositories (
    repository_name,
    owner_name
)
VALUES (
    'enterprise_analytics',
    'database_platform_team'
)
ON CONFLICT (repository_name) DO NOTHING;

INSERT INTO database_queries (
    repository_id,
    query_name,
    query_fingerprint,
    query_text
)
SELECT
    repository_id,
    'Customer Order Analysis',
    'customer-order-analysis-v1',
    'SELECT c.customer_id, COUNT(o.order_id)
     FROM customers c
     JOIN orders o ON o.customer_id = c.customer_id
     WHERE o.order_status = ''COMPLETED''
     GROUP BY c.customer_id'
FROM repositories
WHERE repository_name = 'enterprise_analytics'
ON CONFLICT (repository_id, query_fingerprint) DO NOTHING;


/*
 * Realistic PostgreSQL EXPLAIN (FORMAT JSON) sample.
 */

DO $$
DECLARE
    v_query_id BIGINT;
    v_snapshot_id BIGINT;
    v_plan JSONB;
BEGIN
    SELECT query_id
    INTO v_query_id
    FROM database_queries
    WHERE query_fingerprint = 'customer-order-analysis-v1';

    v_plan := '[
      {
        "Plan": {
          "Node Type": "Hash Join",
          "Join Type": "Inner",
          "Startup Cost": 100.00,
          "Total Cost": 850.00,
          "Plan Rows": 5000,
          "Actual Rows": 4800,
          "Actual Loops": 1,
          "Actual Total Time": 18.50,
          "Plans": [
            {
              "Node Type": "Seq Scan",
              "Relation Name": "orders",
              "Startup Cost": 0,
              "Total Cost": 500,
              "Plan Rows": 100000,
              "Actual Rows": 120000,
              "Actual Loops": 1,
              "Actual Total Time": 10.20,
              "Shared Hit Blocks": 2000,
              "Shared Read Blocks": 300
            },
            {
              "Node Type": "Hash",
              "Startup Cost": 80,
              "Total Cost": 80,
              "Plan Rows": 5000,
              "Actual Rows": 4800,
              "Actual Loops": 1,
              "Plans": [
                {
                  "Node Type": "Seq Scan",
                  "Relation Name": "customers",
                  "Startup Cost": 0,
                  "Total Cost": 80,
                  "Plan Rows": 5000,
                  "Actual Rows": 4800,
                  "Actual Loops": 1,
                  "Actual Total Time": 2.10
                }
              ]
            }
          ]
        },
        "Planning Time": 1.20,
        "Execution Time": 18.50
      }
    ]'::JSONB;

    v_snapshot_id := ingest_execution_plan(
        v_query_id,
        v_plan
    );

    CALL analyze_plan_snapshot(
        v_snapshot_id,
        10,
        1000
    );

    RAISE NOTICE 'Created plan snapshot: %', v_snapshot_id;
END;
$$;


/*
 * Retrieval examples.
 */

-- Complete execution tree:
SELECT *
FROM execution_plan_tree
ORDER BY snapshot_id, node_path;

-- Cardinality-estimation errors:
SELECT *
FROM cardinality_evaluation
WHERE estimation_error_factor >= 10
   OR estimation_direction IN (
       'UNDER_ESTIMATION',
       'OVER_ESTIMATION'
   )
ORDER BY estimation_error_factor DESC NULLS LAST;

-- Aggregate execution statistics:
SELECT *
FROM snapshot_node_summary
ORDER BY snapshot_id;

-- Critical findings:
SELECT *
FROM critical_plan_findings
ORDER BY created_at DESC;

-- Planning and execution history:
SELECT *
FROM query_plan_history
ORDER BY captured_at DESC;

-- Diagnostic distribution:
SELECT
    snapshot_id,
    severity,
    category,
    COUNT(*) AS finding_count
FROM analysis_findings
GROUP BY snapshot_id, severity, category
ORDER BY snapshot_id, severity, category;


/*
 * Demonstrate a second plan snapshot with an index scan.
 *
 * This permits comparison of two plans for the same query.
 */

DO $$
DECLARE
    v_query_id BIGINT;
    v_snapshot_id BIGINT;
    v_plan JSONB;
BEGIN
    SELECT query_id
    INTO v_query_id
    FROM database_queries
    WHERE query_fingerprint = 'customer-order-analysis-v1';

    v_plan := '[
      {
        "Plan": {
          "Node Type": "Index Scan",
          "Relation Name": "orders",
          "Index Name": "idx_orders_customer",
          "Startup Cost": 0.30,
          "Total Cost": 650.00,
          "Plan Rows": 5000,
          "Actual Rows": 4800,
          "Actual Loops": 1,
          "Actual Total Time": 12.00,
          "Shared Hit Blocks": 2500,
          "Shared Read Blocks": 10
        },
        "Planning Time": 0.90,
        "Execution Time": 12.00
      }
    ]'::JSONB;

    v_snapshot_id := ingest_execution_plan(
        v_query_id,
        v_plan
    );

    CALL analyze_plan_snapshot(v_snapshot_id, 10, 1000);

    RAISE NOTICE 'Created candidate snapshot: %', v_snapshot_id;
END;
$$;


/*
 * Compare the two most recent snapshots of the sample query.
 */

SELECT *
FROM compare_plan_snapshots(
    (
        SELECT snapshot_id
        FROM plan_snapshots
        WHERE query_id = (
            SELECT query_id
            FROM database_queries
            WHERE query_fingerprint = 'customer-order-analysis-v1'
        )
        ORDER BY snapshot_id
        LIMIT 1
    ),
    (
        SELECT snapshot_id
        FROM plan_snapshots
        WHERE query_id = (
            SELECT query_id
            FROM database_queries
            WHERE query_fingerprint = 'customer-order-analysis-v1'
        )
        ORDER BY snapshot_id DESC
        LIMIT 1
    )
);


/*
 * Demonstrate transaction rollback for an invalid snapshot.
 *
 * The exception is caught in a subtransaction.
 * The invalid insertion does not persist.
 */

DO $$
BEGIN
    BEGIN
        INSERT INTO plan_snapshots (
            query_id,
            plan_document,
            total_cost,
            estimated_rows
        )
        SELECT
            query_id,
            '{"Plan": {}}'::JSONB,
            -10,
            100
        FROM database_queries
        WHERE query_fingerprint = 'customer-order-analysis-v1';

    EXCEPTION
        WHEN check_violation THEN
            RAISE NOTICE
                'Expected validation failure: invalid plan metrics rejected';
    END;
END;
$$;

COMMIT;
