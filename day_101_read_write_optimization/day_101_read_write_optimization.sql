/*
===============================================================================
READ/WRITE OPTIMIZATION
Workload Separation and Read Replicas
PostgreSQL 15+

This executable script models:
- Transactional primary workloads.
- Read-only replica metadata.
- Replica replay positions and lag.
- Strong, bounded and eventual read policies.
- Read-your-writes routing.
- Idempotent writes.
- Optimistic concurrency.
- Weighted replica selection.
- Health monitoring.
- Workload measurements.
- Routing and eligibility reports.

IMPORTANT:
Actual PostgreSQL physical streaming replication is configured outside SQL.
This script models routing and replication metadata on the primary.
A production application must route SELECT statements to real standby
connections and route mutations to the writable primary.

Run in a dedicated development database.
===============================================================================
*/

BEGIN;

CREATE SCHEMA IF NOT EXISTS workload;

SET search_path TO workload, public;

-- ---------------------------------------------------------------------------
-- 1. Enumerated domain types
-- ---------------------------------------------------------------------------

CREATE TYPE workload.node_role AS ENUM (
    'primary',
    'replica'
);

CREATE TYPE workload.node_status AS ENUM (
    'healthy',
    'degraded',
    'offline'
);

CREATE TYPE workload.consistency_level AS ENUM (
    'strong',
    'bounded',
    'eventual',
    'read_your_writes'
);

CREATE TYPE workload.operation_type AS ENUM (
    'read',
    'write'
);

-- ---------------------------------------------------------------------------
-- 2. Database topology
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS database_nodes (
    node_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    node_name VARCHAR(100) NOT NULL UNIQUE,
    role workload.node_role NOT NULL,
    status workload.node_status NOT NULL DEFAULT 'healthy',
    weight INTEGER NOT NULL DEFAULT 1,
    applied_version BIGINT NOT NULL DEFAULT 0,
    last_heartbeat TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT positive_node_weight CHECK (weight > 0),
    CONSTRAINT nonnegative_node_version CHECK (applied_version >= 0)
);

CREATE UNIQUE INDEX IF NOT EXISTS one_primary_node
ON database_nodes(role)
WHERE role = 'primary';

CREATE INDEX IF NOT EXISTS replica_routing_idx
ON database_nodes(status, applied_version DESC)
WHERE role = 'replica';

-- ---------------------------------------------------------------------------
-- 3. Primary business records
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS customer_transactions (
    transaction_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_name VARCHAR(100) NOT NULL,
    amount NUMERIC(15, 2) NOT NULL,
    version BIGINT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT valid_customer_name CHECK (
        length(trim(customer_name)) BETWEEN 1 AND 100
    ),

    CONSTRAINT valid_transaction_amount CHECK (
        amount > 0 AND amount <= 1000000000
    ),

    CONSTRAINT positive_transaction_version CHECK (version > 0),

    CONSTRAINT unique_transaction_version UNIQUE(version)
);

CREATE INDEX IF NOT EXISTS transactions_customer_idx
ON customer_transactions(customer_name);

CREATE INDEX IF NOT EXISTS transactions_created_idx
ON customer_transactions(created_at DESC);

CREATE INDEX IF NOT EXISTS transactions_version_idx
ON customer_transactions(version DESC);

-- ---------------------------------------------------------------------------
-- 4. Idempotency registry
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS idempotency_registry (
    idempotency_key VARCHAR(128) PRIMARY KEY,
    request_hash TEXT NOT NULL,
    transaction_id BIGINT NOT NULL UNIQUE
        REFERENCES customer_transactions(transaction_id),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

-- ---------------------------------------------------------------------------
-- 5. Read replica workload tracking
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS replica_health (
    node_id BIGINT PRIMARY KEY
        REFERENCES database_nodes(node_id) ON DELETE CASCADE,

    replay_lag_ms NUMERIC(15, 3) NOT NULL DEFAULT 0,
    last_replayed_at TIMESTAMPTZ,
    measured_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT nonnegative_replay_lag CHECK (replay_lag_ms >= 0)
);

-- ---------------------------------------------------------------------------
-- 6. Workload configuration
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS routing_configuration (
    config_id SMALLINT PRIMARY KEY DEFAULT 1,
    maximum_heartbeat_age_seconds INTEGER NOT NULL DEFAULT 60,
    maximum_fallbacks_per_request BOOLEAN NOT NULL DEFAULT TRUE,
    replica_reads_enabled BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT single_routing_configuration CHECK (config_id = 1),
    CONSTRAINT positive_heartbeat_age CHECK (
        maximum_heartbeat_age_seconds > 0
    )
);

INSERT INTO routing_configuration(config_id)
VALUES (1)
ON CONFLICT (config_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 7. Operational metrics
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS workload_metrics (
    metric_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    operation workload.operation_type NOT NULL,
    selected_node BIGINT REFERENCES database_nodes(node_id),
    consistency workload.consistency_level,
    used_fallback BOOLEAN NOT NULL DEFAULT FALSE,
    observed_version BIGINT,
    latency_ms NUMERIC(15, 3) NOT NULL DEFAULT 0,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),

    CONSTRAINT nonnegative_latency CHECK (latency_ms >= 0)
);

CREATE INDEX IF NOT EXISTS workload_metrics_time_idx
ON workload_metrics(occurred_at DESC);

CREATE INDEX IF NOT EXISTS workload_metrics_operation_idx
ON workload_metrics(operation, occurred_at DESC);

CREATE INDEX IF NOT EXISTS workload_metrics_node_idx
ON workload_metrics(selected_node, occurred_at DESC);

-- ---------------------------------------------------------------------------
-- 8. Version allocation
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS cluster_version (
    singleton_id SMALLINT PRIMARY KEY DEFAULT 1,
    current_version BIGINT NOT NULL DEFAULT 0,

    CONSTRAINT single_version_row CHECK (singleton_id = 1),
    CONSTRAINT nonnegative_cluster_version CHECK (current_version >= 0)
);

INSERT INTO cluster_version(singleton_id)
VALUES (1)
ON CONFLICT (singleton_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 9. Node registration
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION register_database_node(
    p_name VARCHAR,
    p_role workload.node_role,
    p_weight INTEGER DEFAULT 1
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_id BIGINT;
BEGIN
    IF p_name IS NULL OR length(trim(p_name)) = 0 THEN
        RAISE EXCEPTION 'Node name cannot be empty';
    END IF;

    IF p_weight <= 0 THEN
        RAISE EXCEPTION 'Node weight must be positive';
    END IF;

    INSERT INTO database_nodes(
        node_name,
        role,
        weight
    )
    VALUES (
        trim(p_name),
        p_role,
        p_weight
    )
    RETURNING node_id INTO v_id;

    IF p_role = 'replica' THEN
        INSERT INTO replica_health(node_id)
        VALUES (v_id);
    END IF;

    RETURN v_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 10. Seed topology
-- ---------------------------------------------------------------------------

INSERT INTO database_nodes(
    node_name,
    role,
    weight,
    applied_version
)
VALUES (
    'primary-01',
    'primary',
    1,
    0
)
ON CONFLICT (node_name) DO NOTHING;

INSERT INTO database_nodes(
    node_name,
    role,
    weight,
    applied_version
)
VALUES
    ('replica-01', 'replica', 3, 0),
    ('replica-02', 'replica', 2, 0),
    ('replica-03', 'replica', 1, 0)
ON CONFLICT (node_name) DO NOTHING;

INSERT INTO replica_health(node_id)
SELECT node_id
FROM database_nodes
WHERE role = 'replica'
ON CONFLICT (node_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 11. Idempotent primary write function
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION create_transaction(
    p_customer VARCHAR,
    p_amount NUMERIC,
    p_idempotency_key VARCHAR
)
RETURNS TABLE (
    transaction_id BIGINT,
    committed_version BIGINT,
    was_existing BOOLEAN
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_version BIGINT;
    v_id BIGINT;
    v_existing BIGINT;
    v_hash TEXT;
    v_existing_hash TEXT;
BEGIN
    IF p_customer IS NULL OR
       length(trim(p_customer)) NOT BETWEEN 1 AND 100 THEN
        RAISE EXCEPTION 'Invalid customer name';
    END IF;

    IF p_amount IS NULL OR
       p_amount <= 0 OR
       p_amount > 1000000000 THEN
        RAISE EXCEPTION 'Invalid transaction amount';
    END IF;

    IF p_idempotency_key IS NULL OR
       length(p_idempotency_key) NOT BETWEEN 1 AND 128 THEN
        RAISE EXCEPTION 'Invalid idempotency key';
    END IF;

    v_hash := md5(
        jsonb_build_object(
            'customer', trim(p_customer),
            'amount', p_amount
        )::TEXT
    );

    -- Serialize version allocation and writes.
    UPDATE cluster_version
    SET current_version = current_version + 1
    WHERE singleton_id = 1
    RETURNING current_version INTO v_version;

    -- The advisory lock serializes identical keys in this workflow.
    PERFORM pg_advisory_xact_lock(
        hashtextextended(p_idempotency_key, 0)
    );

    SELECT
        ir.transaction_id,
        ir.request_hash
    INTO
        v_existing,
        v_existing_hash
    FROM idempotency_registry ir
    WHERE ir.idempotency_key = p_idempotency_key;

    IF FOUND THEN
        -- Restore the version counter when no new write is required.
        UPDATE cluster_version
        SET current_version = current_version - 1
        WHERE singleton_id = 1;

        IF v_existing_hash <> v_hash THEN
            RAISE EXCEPTION
                'Idempotency key reused with different input';
        END IF;

        RETURN QUERY
        SELECT
            ct.transaction_id,
            ct.version,
            TRUE
        FROM customer_transactions ct
        WHERE ct.transaction_id = v_existing;

        RETURN;
    END IF;

    INSERT INTO customer_transactions(
        customer_name,
        amount,
        version
    )
    VALUES (
        trim(p_customer),
        p_amount,
        v_version
    )
    RETURNING customer_transactions.transaction_id
    INTO v_id;

    INSERT INTO idempotency_registry(
        idempotency_key,
        request_hash,
        transaction_id
    )
    VALUES (
        p_idempotency_key,
        v_hash,
        v_id
    );

    -- This metadata is updated on the primary only.
    UPDATE database_nodes
    SET applied_version = v_version,
        last_heartbeat = clock_timestamp()
    WHERE role = 'primary';

    RETURN QUERY
    SELECT v_id, v_version, FALSE;
END;
$$;

-- ---------------------------------------------------------------------------
-- 12. Replica heartbeat and replay metadata
-- ---------------------------------------------------------------------------

CREATE OR REPLACE PROCEDURE update_replica_health(
    p_node_name VARCHAR,
    p_applied_version BIGINT,
    p_replay_lag_ms NUMERIC
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_node_id BIGINT;
    v_primary_version BIGINT;
BEGIN
    IF p_applied_version < 0 OR p_replay_lag_ms < 0 THEN
        RAISE EXCEPTION 'Invalid replication measurements';
    END IF;

    SELECT applied_version
    INTO v_primary_version
    FROM database_nodes
    WHERE role = 'primary';

    SELECT node_id
    INTO v_node_id
    FROM database_nodes
    WHERE node_name = p_node_name
      AND role = 'replica';

    IF v_node_id IS NULL THEN
        RAISE EXCEPTION 'Replica does not exist: %', p_node_name;
    END IF;

    IF p_applied_version > v_primary_version THEN
        RAISE EXCEPTION
            'Replica version cannot exceed primary version';
    END IF;

    UPDATE database_nodes
    SET applied_version = p_applied_version,
        status = 'healthy',
        last_heartbeat = clock_timestamp()
    WHERE node_id = v_node_id;

    UPDATE replica_health
    SET replay_lag_ms = p_replay_lag_ms,
        last_replayed_at = clock_timestamp(),
        measured_at = clock_timestamp()
    WHERE node_id = v_node_id;
END;
$$;

-- ---------------------------------------------------------------------------
-- 13. Replica selection function
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION select_read_node(
    p_consistency workload.consistency_level,
    p_maximum_lag_versions BIGINT DEFAULT 0,
    p_last_write_version BIGINT DEFAULT 0,
    p_allow_fallback BOOLEAN DEFAULT TRUE
)
RETURNS TABLE (
    selected_node_id BIGINT,
    selected_node_name VARCHAR,
    selected_role workload.node_role,
    fallback_used BOOLEAN,
    selected_version BIGINT,
    lag_versions BIGINT
)
LANGUAGE plpgsql
AS $$
DECLARE
    v_primary database_nodes%ROWTYPE;
    v_minimum_version BIGINT;
    v_selected database_nodes%ROWTYPE;
    v_config routing_configuration%ROWTYPE;
BEGIN
    IF p_maximum_lag_versions < 0 OR
       p_last_write_version < 0 THEN
        RAISE EXCEPTION 'Version requirements cannot be negative';
    END IF;

    SELECT *
    INTO v_primary
    FROM database_nodes
    WHERE role = 'primary'
      AND status = 'healthy';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Healthy primary is unavailable';
    END IF;

    SELECT *
    INTO v_config
    FROM routing_configuration
    WHERE config_id = 1;

    IF p_consistency = 'strong' THEN
        RETURN QUERY
        SELECT
            v_primary.node_id,
            v_primary.node_name,
            v_primary.role,
            FALSE,
            v_primary.applied_version,
            0::BIGINT;
        RETURN;
    END IF;

    CASE p_consistency
        WHEN 'bounded' THEN
            v_minimum_version := GREATEST(
                0,
                v_primary.applied_version - p_maximum_lag_versions
            );

        WHEN 'read_your_writes' THEN
            v_minimum_version := p_last_write_version;

        ELSE
            v_minimum_version := 0;
    END CASE;

    IF v_config.replica_reads_enabled THEN
        SELECT dn.*
        INTO v_selected
        FROM database_nodes dn
        WHERE dn.role = 'replica'
          AND dn.status = 'healthy'
          AND dn.applied_version >= v_minimum_version
          AND dn.last_heartbeat >
              clock_timestamp() -
              make_interval(
                  secs => v_config.maximum_heartbeat_age_seconds
              )
        ORDER BY
            dn.weight DESC,
            dn.applied_version DESC,
            dn.node_id
        LIMIT 1;
    END IF;

    IF FOUND THEN
        RETURN QUERY
        SELECT
            v_selected.node_id,
            v_selected.node_name,
            v_selected.role,
            FALSE,
            v_selected.applied_version,
            v_primary.applied_version - v_selected.applied_version;
        RETURN;
    END IF;

    IF NOT p_allow_fallback OR
       NOT v_config.maximum_fallbacks_per_request THEN
        RAISE EXCEPTION
            'No eligible replica satisfies the consistency policy';
    END IF;

    RETURN QUERY
    SELECT
        v_primary.node_id,
        v_primary.node_name,
        v_primary.role,
        TRUE,
        v_primary.applied_version,
        0::BIGINT;
END;
$$;

-- ---------------------------------------------------------------------------
-- 14. Optimistic concurrency function
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION update_transaction_amount(
    p_transaction_id BIGINT,
    p_new_amount NUMERIC,
    p_expected_version BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_new_version BIGINT;
BEGIN
    IF p_new_amount <= 0 OR p_new_amount > 1000000000 THEN
        RAISE EXCEPTION 'Invalid transaction amount';
    END IF;

    UPDATE cluster_version
    SET current_version = current_version + 1
    WHERE singleton_id = 1
    RETURNING current_version INTO v_new_version;

    UPDATE customer_transactions
    SET amount = p_new_amount,
        version = v_new_version
    WHERE transaction_id = p_transaction_id
      AND version = p_expected_version;

    IF NOT FOUND THEN
        UPDATE cluster_version
        SET current_version = current_version - 1
        WHERE singleton_id = 1;

        RAISE EXCEPTION
            'Optimistic concurrency conflict for transaction %',
            p_transaction_id;
    END IF;

    UPDATE database_nodes
    SET applied_version = v_new_version,
        last_heartbeat = clock_timestamp()
    WHERE role = 'primary';

    RETURN v_new_version;
END;
$$;

-- ---------------------------------------------------------------------------
-- 15. Workload measurement procedure
-- ---------------------------------------------------------------------------

CREATE OR REPLACE PROCEDURE record_workload(
    p_operation workload.operation_type,
    p_node_id BIGINT,
    p_consistency workload.consistency_level,
    p_fallback BOOLEAN,
    p_observed_version BIGINT,
    p_latency_ms NUMERIC
)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_latency_ms < 0 THEN
        RAISE EXCEPTION 'Latency cannot be negative';
    END IF;

    INSERT INTO workload_metrics(
        operation,
        selected_node,
        consistency,
        used_fallback,
        observed_version,
        latency_ms
    )
    VALUES (
        p_operation,
        p_node_id,
        p_consistency,
        p_fallback,
        p_observed_version,
        p_latency_ms
    );
END;
$$;

-- ---------------------------------------------------------------------------
-- 16. Routing and replication views
-- ---------------------------------------------------------------------------

CREATE OR REPLACE VIEW replica_lag_report AS
SELECT
    replica.node_id,
    replica.node_name,
    replica.status,
    replica.applied_version,
    primary_node.applied_version AS primary_version,
    primary_node.applied_version - replica.applied_version
        AS lag_versions,
    COALESCE(health.replay_lag_ms, 0) AS replay_lag_ms,
    health.last_replayed_at,
    replica.last_heartbeat
FROM database_nodes replica
CROSS JOIN database_nodes primary_node
LEFT JOIN replica_health health
    ON health.node_id = replica.node_id
WHERE replica.role = 'replica'
  AND primary_node.role = 'primary';

CREATE OR REPLACE VIEW workload_summary AS
SELECT
    operation,
    selected_node,
    consistency,
    COUNT(*) AS request_count,
    COUNT(*) FILTER (
        WHERE used_fallback
    ) AS fallback_count,
    ROUND(AVG(latency_ms), 3) AS average_latency_ms,
    ROUND(
        PERCENTILE_CONT(0.95)
        WITHIN GROUP (ORDER BY latency_ms)::NUMERIC,
        3
    ) AS p95_latency_ms
FROM workload_metrics
GROUP BY operation, selected_node, consistency;

CREATE OR REPLACE VIEW transaction_summary AS
SELECT
    COUNT(*) AS transaction_count,
    COUNT(DISTINCT customer_name) AS customer_count,
    SUM(amount) AS total_amount,
    MAX(version) AS latest_version
FROM customer_transactions;

-- ---------------------------------------------------------------------------
-- 17. Sample transactional workload
-- ---------------------------------------------------------------------------

DO $$
DECLARE
    v_primary BIGINT;
    v_replica_1 BIGINT;
    v_replica_2 BIGINT;
    v_replica_3 BIGINT;
    v_result RECORD;
BEGIN
    SELECT node_id INTO v_primary
    FROM database_nodes
    WHERE role = 'primary';

    SELECT node_id INTO v_replica_1
    FROM database_nodes
    WHERE node_name = 'replica-01';

    SELECT node_id INTO v_replica_2
    FROM database_nodes
    WHERE node_name = 'replica-02';

    SELECT node_id INTO v_replica_3
    FROM database_nodes
    WHERE node_name = 'replica-03';

    -- Primary write workload.
    SELECT * INTO v_result
    FROM create_transaction(
        'Northwind Ltd',
        12500.50,
        'order-001'
    );

    RAISE NOTICE
        'Created transaction %, version %',
        v_result.transaction_id,
        v_result.committed_version;

    -- Same key and same input returns the original transaction.
    SELECT * INTO v_result
    FROM create_transaction(
        'Northwind Ltd',
        12500.50,
        'order-001'
    );

    IF NOT v_result.was_existing THEN
        RAISE EXCEPTION 'Idempotency test failed';
    END IF;

    -- Additional primary writes.
    PERFORM create_transaction(
        'Contoso Ltd',
        4500.00,
        'order-002'
    );

    PERFORM create_transaction(
        'Fabrikam Ltd',
        900.00,
        'order-003'
    );

    PERFORM create_transaction(
        'Adventure Works',
        18000.00,
        'order-004'
    );

    -- Demonstrate replica lag: all replicas are still behind.
    CALL update_replica_health(
        'replica-01', 0, 120
    );

    CALL update_replica_health(
        'replica-02', 0, 250
    );

    CALL update_replica_health(
        'replica-03', 0, 500
    );

    -- Synchronize two replicas with the current primary version.
    CALL update_replica_health(
        'replica-01',
        (SELECT current_version FROM cluster_version),
        5
    );

    CALL update_replica_health(
        'replica-02',
        (SELECT current_version FROM cluster_version),
        12
    );

    -- Keep the third replica behind to demonstrate bounded lag.
    CALL update_replica_health(
        'replica-03',
        1,
        500
    );

    -- Example primary and replica workload observations.
    CALL record_workload(
        'write',
        v_primary,
        'strong',
        FALSE,
        (SELECT current_version FROM cluster_version),
        8.5
    );

    CALL record_workload(
        'read',
        v_replica_1,
        'eventual',
        FALSE,
        (SELECT applied_version
         FROM database_nodes
         WHERE node_id = v_replica_1),
        2.2
    );

    CALL record_workload(
        'read',
        v_replica_2,
        'bounded',
        FALSE,
        (SELECT applied_version
         FROM database_nodes
         WHERE node_id = v_replica_2),
        2.8
    );

    CALL record_workload(
        'read',
        v_primary,
        'strong',
        FALSE,
        (SELECT applied_version
         FROM database_nodes
         WHERE node_id = v_primary),
        7.1
    );

    CALL record_workload(
        'read',
        v_primary,
        'bounded',
        TRUE,
        (SELECT applied_version
         FROM database_nodes
         WHERE node_id = v_primary),
        7.4
    );

    -- Explicitly retain the third node identifier for reporting.
    RAISE NOTICE
        'Replica identifiers: %, %, %',
        v_replica_1, v_replica_2, v_replica_3;
END;
$$;

-- ---------------------------------------------------------------------------
-- 18. Retrieval: business records
-- ---------------------------------------------------------------------------

SELECT
    transaction_id,
    customer_name,
    amount,
    version,
    created_at
FROM customer_transactions
ORDER BY transaction_id;

-- ---------------------------------------------------------------------------
-- 19. Retrieval: replica health and lag
-- ---------------------------------------------------------------------------

SELECT *
FROM replica_lag_report
ORDER BY lag_versions, node_name;

-- ---------------------------------------------------------------------------
-- 20. Evaluation: strong consistency routing
-- ---------------------------------------------------------------------------

SELECT *
FROM select_read_node(
    'strong',
    0,
    0,
    TRUE
);

-- ---------------------------------------------------------------------------
-- 21. Evaluation: bounded-staleness routing
-- ---------------------------------------------------------------------------

SELECT *
FROM select_read_node(
    'bounded',
    0,
    0,
    TRUE
);

-- ---------------------------------------------------------------------------
-- 22. Evaluation: eventual consistency routing
-- ---------------------------------------------------------------------------

SELECT *
FROM select_read_node(
    'eventual',
    0,
    0,
    TRUE
);

-- ---------------------------------------------------------------------------
-- 23. Evaluation: read-your-writes routing
-- ---------------------------------------------------------------------------

SELECT *
FROM select_read_node(
    'read_your_writes',
    0,
    2,
    TRUE
);

-- ---------------------------------------------------------------------------
-- 24. Aggregation: workload distribution
-- ---------------------------------------------------------------------------

SELECT
    operation,
    COUNT(*) AS total_requests,
    COUNT(*) FILTER (
        WHERE used_fallback
    ) AS fallback_requests,
    ROUND(AVG(latency_ms), 3) AS average_latency_ms,
    ROUND(SUM(latency_ms), 3) AS cumulative_latency_ms
FROM workload_metrics
GROUP BY operation
ORDER BY operation;

-- ---------------------------------------------------------------------------
-- 25. Reporting: per-node workload distribution
-- ---------------------------------------------------------------------------

SELECT
    COALESCE(dn.node_name, 'unassigned') AS node_name,
    dn.role,
    COUNT(*) AS requests,
    COUNT(*) FILTER (
        WHERE wm.operation = 'read'
    ) AS reads,
    COUNT(*) FILTER (
        WHERE wm.operation = 'write'
    ) AS writes,
    ROUND(AVG(wm.latency_ms), 3) AS average_latency_ms
FROM workload_metrics wm
LEFT JOIN database_nodes dn
    ON dn.node_id = wm.selected_node
GROUP BY dn.node_name, dn.role
ORDER BY requests DESC;

-- ---------------------------------------------------------------------------
-- 26. Reporting: replica read percentage
-- ---------------------------------------------------------------------------

SELECT
    COUNT(*) FILTER (
        WHERE dn.role = 'replica'
    ) AS replica_reads,
    COUNT(*) FILTER (
        WHERE dn.role = 'primary'
    ) AS primary_reads,
    ROUND(
        100.0 *
        COUNT(*) FILTER (WHERE dn.role = 'replica') /
        NULLIF(COUNT(*), 0),
        2
    ) AS replica_read_percentage
FROM workload_metrics wm
JOIN database_nodes dn
    ON dn.node_id = wm.selected_node
WHERE wm.operation = 'read';

-- ---------------------------------------------------------------------------
-- 27. Reporting: transaction summary
-- ---------------------------------------------------------------------------

SELECT *
FROM transaction_summary;

-- ---------------------------------------------------------------------------
-- 28. Validation: replica version cannot exceed primary
-- ---------------------------------------------------------------------------

SELECT
    node_name,
    applied_version,
    primary_version,
    lag_versions,
    CASE
        WHEN lag_versions < 0 THEN 'INVALID'
        WHEN lag_versions = 0 THEN 'SYNCHRONIZED'
        ELSE 'LAGGING'
    END AS replication_state
FROM replica_lag_report;

-- ---------------------------------------------------------------------------
-- 29. Workflow processing: optimistic concurrency
-- ---------------------------------------------------------------------------

DO $$
DECLARE
    v_transaction_id BIGINT;
    v_current_version BIGINT;
BEGIN
    SELECT transaction_id, version
    INTO v_transaction_id, v_current_version
    FROM customer_transactions
    WHERE customer_name = 'Contoso Ltd'
    ORDER BY transaction_id
    LIMIT 1;

    IF v_transaction_id IS NOT NULL THEN
        PERFORM update_transaction_amount(
            v_transaction_id,
            4750.00,
            v_current_version
        );
    END IF;
END;
$$;

-- ---------------------------------------------------------------------------
-- 30. Validation: conflicting idempotency key
-- ---------------------------------------------------------------------------

DO $$
BEGIN
    BEGIN
        PERFORM create_transaction(
            'Different Customer',
            100,
            'order-001'
        );

        RAISE EXCEPTION
            'Conflicting idempotency key was accepted';
    EXCEPTION
        WHEN raise_exception THEN
            IF SQLERRM NOT LIKE
                'Idempotency key reused with different input%' THEN
                RAISE;
            END IF;

            RAISE NOTICE
                'Conflicting idempotency key correctly rejected';
    END;
END;
$$;

-- ---------------------------------------------------------------------------
-- 31. Demonstrate fallback when a replica is offline
-- ---------------------------------------------------------------------------

UPDATE database_nodes
SET status = 'offline'
WHERE node_name = 'replica-01';

SELECT *
FROM select_read_node(
    'bounded',
    0,
    0,
    TRUE
);

UPDATE database_nodes
SET status = 'healthy',
    last_heartbeat = clock_timestamp()
WHERE node_name = 'replica-01';

-- ---------------------------------------------------------------------------
-- 32. Final operational report
-- ---------------------------------------------------------------------------

SELECT
    node_name,
    role,
    status,
    applied_version,
    last_heartbeat
FROM database_nodes
ORDER BY role, node_name;

SELECT *
FROM workload_summary
ORDER BY request_count DESC;

SELECT *
FROM replica_lag_report
ORDER BY lag_versions DESC;

COMMIT;

/*
===============================================================================
PRODUCTION INTEGRATION NOTES

1. Physical replication:
   Configure PostgreSQL streaming replication, WAL retention, replication
   slots, standby recovery, TLS and authentication outside this script.

2. Real replica reads:
   Establish separate connection pools for primary and standby endpoints.
   Route writes and consistency-sensitive reads to the primary connection.

3. Lag measurements:
   On a standby, monitor pg_last_wal_receive_lsn(),
   pg_last_wal_replay_lsn() and pg_last_xact_replay_timestamp().
   Compare LSN positions with the primary.

4. Transactions:
   Keep related writes within a primary transaction. Do not split a
   transactional unit across independent read and write pools.

5. Consistency:
   Eventual reads can return stale or missing data. Strong reads require
   primary routing or a suitable synchronous replication guarantee.
   Version metadata alone does not establish real-time consistency.

6. Security:
   Use TLS, restricted database roles, least privilege, credential
   rotation and parameterized application queries.

7. Monitoring:
   Track replica lag, primary utilization, pool saturation, query latency,
   replication failures, fallback rate and read distribution.

8. Scaling:
   Additional replicas increase read capacity only when workload,
   connection limits, storage throughput and replication bandwidth
   permit it.

The routing functions are a metadata simulation, not a replacement
for physical PostgreSQL replication or a production connection router.
===============================================================================
*/
