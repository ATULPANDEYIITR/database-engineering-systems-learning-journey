-- ============================================================
-- CONNECTION MANAGEMENT
-- Connection pools, connection limits and database governance
-- PostgreSQL 14+
-- ============================================================

BEGIN;

CREATE SCHEMA IF NOT EXISTS connection_mgmt;

SET search_path TO connection_mgmt, public;

-- ------------------------------------------------------------
-- Domain types
-- ------------------------------------------------------------

CREATE TYPE connection_state AS ENUM (
    'idle',
    'active',
    'closed',
    'failed'
);

CREATE TYPE allocation_state AS ENUM (
    'requested',
    'allocated',
    'released',
    'rejected',
    'expired'
);

CREATE TYPE health_state AS ENUM (
    'healthy',
    'unhealthy',
    'unknown'
);

CREATE TYPE application_state AS ENUM (
    'active',
    'suspended',
    'disabled'
);

-- ------------------------------------------------------------
-- Database servers
-- ------------------------------------------------------------

CREATE TABLE database_servers (
    server_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    server_name VARCHAR(120) NOT NULL UNIQUE,
    host_name VARCHAR(255) NOT NULL,
    port INTEGER NOT NULL DEFAULT 5432,
    database_name VARCHAR(120) NOT NULL,
    max_connections INTEGER NOT NULL,
    reserved_connections INTEGER NOT NULL DEFAULT 0,
    maintenance_mode BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT valid_server_port
        CHECK (port BETWEEN 1 AND 65535),

    CONSTRAINT valid_connection_capacity
        CHECK (
            max_connections > 0
            AND reserved_connections >= 0
            AND reserved_connections < max_connections
        )
);

-- ------------------------------------------------------------
-- Application registrations
-- ------------------------------------------------------------

CREATE TABLE applications (
    application_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    application_name VARCHAR(120) NOT NULL UNIQUE,
    application_role VARCHAR(120) NOT NULL,
    state application_state NOT NULL DEFAULT 'active',
    registered_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE application_server_access (
    application_id BIGINT NOT NULL
        REFERENCES applications(application_id),
    server_id BIGINT NOT NULL
        REFERENCES database_servers(server_id),
    authorized BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    PRIMARY KEY (application_id, server_id)
);

-- ------------------------------------------------------------
-- Connection pool definitions
-- ------------------------------------------------------------

CREATE TABLE connection_pools (
    pool_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    pool_name VARCHAR(120) NOT NULL UNIQUE,

    server_id BIGINT NOT NULL
        REFERENCES database_servers(server_id),

    application_id BIGINT NOT NULL
        REFERENCES applications(application_id),

    min_size INTEGER NOT NULL DEFAULT 1,
    max_size INTEGER NOT NULL,
    acquire_timeout_ms INTEGER NOT NULL DEFAULT 2000,
    idle_timeout_seconds INTEGER NOT NULL DEFAULT 60,
    max_lifetime_seconds INTEGER NOT NULL DEFAULT 300,

    enabled BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT valid_pool_capacity
        CHECK (
            min_size >= 0
            AND max_size >= 1
            AND min_size <= max_size
        ),

    CONSTRAINT valid_pool_timeouts
        CHECK (
            acquire_timeout_ms > 0
            AND idle_timeout_seconds > 0
            AND max_lifetime_seconds > 0
        ),

    CONSTRAINT unique_application_server_pool
        UNIQUE (application_id, server_id)
);

CREATE INDEX idx_pools_server
    ON connection_pools(server_id);

CREATE INDEX idx_pools_application
    ON connection_pools(application_id);

-- ------------------------------------------------------------
-- Physical or logical connections
-- ------------------------------------------------------------

CREATE TABLE managed_connections (
    connection_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    pool_id BIGINT NOT NULL
        REFERENCES connection_pools(pool_id),

    state connection_state NOT NULL DEFAULT 'idle',
    health health_state NOT NULL DEFAULT 'healthy',

    backend_pid INTEGER,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_used_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    acquired_at TIMESTAMPTZ,
    released_at TIMESTAMPTZ,

    usage_count BIGINT NOT NULL DEFAULT 0,

    CONSTRAINT valid_usage_count
        CHECK (usage_count >= 0),

    CONSTRAINT valid_connection_timestamps
        CHECK (
            released_at IS NULL
            OR acquired_at IS NULL
            OR released_at >= acquired_at
        )
);

CREATE INDEX idx_connections_pool_state
    ON managed_connections(pool_id, state);

CREATE INDEX idx_connections_active
    ON managed_connections(pool_id, acquired_at)
    WHERE state = 'active';

CREATE INDEX idx_connections_last_used
    ON managed_connections(last_used_at);

-- ------------------------------------------------------------
-- Connection acquisition requests
-- ------------------------------------------------------------

CREATE TABLE connection_requests (
    request_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    pool_id BIGINT NOT NULL
        REFERENCES connection_pools(pool_id),

    application_id BIGINT NOT NULL
        REFERENCES applications(application_id),

    allocation_status allocation_state NOT NULL DEFAULT 'requested',

    connection_id BIGINT
        REFERENCES managed_connections(connection_id),

    requested_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    completed_at TIMESTAMPTZ,

    wait_duration_ms BIGINT,

    rejection_reason TEXT,

    CONSTRAINT valid_wait_duration
        CHECK (
            wait_duration_ms IS NULL
            OR wait_duration_ms >= 0
        )
);

CREATE INDEX idx_requests_pool_status
    ON connection_requests(pool_id, allocation_status);

CREATE INDEX idx_requests_recent
    ON connection_requests(requested_at DESC);

-- ------------------------------------------------------------
-- Connection event audit
-- ------------------------------------------------------------

CREATE TABLE connection_events (
    event_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    connection_id BIGINT
        REFERENCES managed_connections(connection_id),

    pool_id BIGINT NOT NULL
        REFERENCES connection_pools(pool_id),

    event_type VARCHAR(40) NOT NULL,
    event_details JSONB NOT NULL DEFAULT '{}'::JSONB,
    recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CONSTRAINT valid_event_type
        CHECK (
            event_type IN (
                'created',
                'acquired',
                'released',
                'failed',
                'invalidated',
                'expired',
                'destroyed'
            )
        )
);

CREATE INDEX idx_connection_events_pool_date
    ON connection_events(pool_id, recorded_at DESC);

-- ------------------------------------------------------------
-- Operational policy
-- ------------------------------------------------------------

CREATE TABLE connection_policies (
    policy_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    server_id BIGINT NOT NULL
        REFERENCES database_servers(server_id),

    policy_name VARCHAR(120) NOT NULL,

    maximum_application_connections INTEGER NOT NULL,
    maximum_waiting_requests INTEGER NOT NULL DEFAULT 100,

    allow_new_connections BOOLEAN NOT NULL DEFAULT TRUE,
    enforce_application_access BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    UNIQUE (server_id, policy_name),

    CHECK (maximum_application_connections > 0),
    CHECK (maximum_waiting_requests >= 0)
);

-- ------------------------------------------------------------
-- Capacity enforcement
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION validate_pool_capacity()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    server_limit INTEGER;
    reserved_limit INTEGER;
    configured_total BIGINT;
BEGIN
    SELECT
        max_connections,
        reserved_connections
    INTO
        server_limit,
        reserved_limit
    FROM database_servers
    WHERE server_id = NEW.server_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Database server does not exist';
    END IF;

    IF NEW.max_size > server_limit - reserved_limit THEN
        RAISE EXCEPTION
            'Pool maximum % exceeds available server capacity %',
            NEW.max_size,
            server_limit - reserved_limit;
    END IF;

    SELECT COALESCE(SUM(max_size), 0)
    INTO configured_total
    FROM connection_pools
    WHERE server_id = NEW.server_id
      AND pool_id <> COALESCE(NEW.pool_id, -1)
      AND enabled = TRUE;

    IF configured_total + NEW.max_size >
       server_limit - reserved_limit THEN
        RAISE EXCEPTION
            'Combined application pool limits exceed server capacity';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_pool_capacity
BEFORE INSERT OR UPDATE OF server_id, max_size, enabled
ON connection_pools
FOR EACH ROW
EXECUTE FUNCTION validate_pool_capacity();

-- ------------------------------------------------------------
-- Validate application access
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION validate_connection_request()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    pool_application BIGINT;
    pool_server BIGINT;
    application_status application_state;
    pool_enabled BOOLEAN;
    access_allowed BOOLEAN;
    maintenance BOOLEAN;
BEGIN
    SELECT
        p.application_id,
        p.server_id,
        p.enabled,
        a.state,
        s.maintenance_mode
    INTO
        pool_application,
        pool_server,
        pool_enabled,
        application_status,
        maintenance
    FROM connection_pools p
    JOIN applications a
      ON a.application_id = p.application_id
    JOIN database_servers s
      ON s.server_id = p.server_id
    WHERE p.pool_id = NEW.pool_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown connection pool';
    END IF;

    IF NEW.application_id <> pool_application THEN
        RAISE EXCEPTION
            'Application does not own this connection pool';
    END IF;

    IF application_status <> 'active' THEN
        RAISE EXCEPTION 'Application is not active';
    END IF;

    IF NOT pool_enabled THEN
        RAISE EXCEPTION 'Connection pool is disabled';
    END IF;

    IF maintenance THEN
        RAISE EXCEPTION 'Database server is in maintenance mode';
    END IF;

    SELECT authorized
    INTO access_allowed
    FROM application_server_access
    WHERE application_id = NEW.application_id
      AND server_id = pool_server;

    IF NOT FOUND OR NOT access_allowed THEN
        RAISE EXCEPTION 'Application is not authorized';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_connection_request
BEFORE INSERT
ON connection_requests
FOR EACH ROW
EXECUTE FUNCTION validate_connection_request();

-- ------------------------------------------------------------
-- Connection creation
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION create_managed_connection(
    p_pool_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    configured_min INTEGER;
    configured_max INTEGER;
    current_total INTEGER;
    new_connection_id BIGINT;
BEGIN
    SELECT min_size, max_size
    INTO configured_min, configured_max
    FROM connection_pools
    WHERE pool_id = p_pool_id
      AND enabled = TRUE
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pool is unavailable';
    END IF;

    SELECT COUNT(*)
    INTO current_total
    FROM managed_connections
    WHERE pool_id = p_pool_id
      AND state IN ('idle', 'active');

    IF current_total >= configured_max THEN
        RAISE EXCEPTION 'Pool maximum connection limit reached';
    END IF;

    INSERT INTO managed_connections(pool_id)
    VALUES (p_pool_id)
    RETURNING connection_id INTO new_connection_id;

    INSERT INTO connection_events(
        connection_id,
        pool_id,
        event_type,
        event_details
    )
    VALUES (
        new_connection_id,
        p_pool_id,
        'created',
        jsonb_build_object(
            'created_by', 'connection_manager'
        )
    );

    RETURN new_connection_id;
END;
$$;

-- ------------------------------------------------------------
-- Acquire connection using row-level locking
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION acquire_connection(
    p_pool_id BIGINT,
    p_application_id BIGINT
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    selected_connection BIGINT;
    current_active INTEGER;
    configured_max INTEGER;
    request_id_value BIGINT;
BEGIN
    INSERT INTO connection_requests(
        pool_id,
        application_id
    )
    VALUES (
        p_pool_id,
        p_application_id
    )
    RETURNING request_id INTO request_id_value;

    SELECT max_size
    INTO configured_max
    FROM connection_pools
    WHERE pool_id = p_pool_id
      AND enabled = TRUE
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Pool unavailable';
    END IF;

    SELECT COUNT(*)
    INTO current_active
    FROM managed_connections
    WHERE pool_id = p_pool_id
      AND state = 'active';

    IF current_active >= configured_max THEN
        UPDATE connection_requests
        SET
            allocation_status = 'rejected',
            rejection_reason = 'Active connection limit reached',
            completed_at = NOW()
        WHERE request_id = request_id_value;

        RAISE EXCEPTION 'Pool capacity exhausted';
    END IF;

    SELECT connection_id
    INTO selected_connection
    FROM managed_connections
    WHERE pool_id = p_pool_id
      AND state = 'idle'
      AND health = 'healthy'
    ORDER BY last_used_at
    FOR UPDATE SKIP LOCKED
    LIMIT 1;

    IF selected_connection IS NULL THEN
        selected_connection :=
            create_managed_connection(p_pool_id);
    END IF;

    UPDATE managed_connections
    SET
        state = 'active',
        acquired_at = NOW(),
        released_at = NULL,
        last_used_at = NOW(),
        usage_count = usage_count + 1
    WHERE connection_id = selected_connection;

    UPDATE connection_requests
    SET
        allocation_status = 'allocated',
        connection_id = selected_connection,
        completed_at = NOW(),
        wait_duration_ms = 0
    WHERE request_id = request_id_value;

    INSERT INTO connection_events(
        connection_id,
        pool_id,
        event_type
    )
    VALUES (
        selected_connection,
        p_pool_id,
        'acquired'
    );

    RETURN selected_connection;
END;
$$;

-- ------------------------------------------------------------
-- Release connection
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION release_connection(
    p_connection_id BIGINT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    current_pool BIGINT;
    current_health health_state;
    current_state connection_state;
    lifetime_seconds INTEGER;
BEGIN
    SELECT
        c.pool_id,
        c.health,
        c.state,
        p.max_lifetime_seconds
    INTO
        current_pool,
        current_health,
        current_state,
        lifetime_seconds
    FROM managed_connections c
    JOIN connection_pools p
      ON p.pool_id = c.pool_id
    WHERE c.connection_id = p_connection_id
    FOR UPDATE OF c;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Connection does not exist';
    END IF;

    IF current_state <> 'active' THEN
        RAISE EXCEPTION 'Connection is not active';
    END IF;

    IF current_health <> 'healthy'
       OR EXISTS (
           SELECT 1
           FROM managed_connections
           WHERE connection_id = p_connection_id
             AND created_at <
                 NOW() - make_interval(
                     secs => lifetime_seconds
                 )
       )
    THEN
        UPDATE managed_connections
        SET
            state = 'closed',
            health = 'unhealthy',
            released_at = NOW(),
            last_used_at = NOW()
        WHERE connection_id = p_connection_id;

        INSERT INTO connection_events(
            connection_id,
            pool_id,
            event_type
        )
        VALUES (
            p_connection_id,
            current_pool,
            'destroyed'
        );

    ELSE
        UPDATE managed_connections
        SET
            state = 'idle',
            released_at = NOW(),
            last_used_at = NOW()
        WHERE connection_id = p_connection_id;

        INSERT INTO connection_events(
            connection_id,
            pool_id,
            event_type
        )
        VALUES (
            p_connection_id,
            current_pool,
            'released'
        );
    END IF;

    UPDATE connection_requests
    SET allocation_status = 'released'
    WHERE connection_id = p_connection_id
      AND allocation_status = 'allocated';
END;
$$;

-- ------------------------------------------------------------
-- Connection invalidation
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION invalidate_connection(
    p_connection_id BIGINT,
    p_reason TEXT
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
DECLARE
    current_pool BIGINT;
BEGIN
    UPDATE managed_connections
    SET
        health = 'unhealthy',
        state = CASE
            WHEN state = 'idle' THEN 'failed'::connection_state
            ELSE state
        END
    WHERE connection_id = p_connection_id
    RETURNING pool_id INTO current_pool;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown connection';
    END IF;

    INSERT INTO connection_events(
        connection_id,
        pool_id,
        event_type,
        event_details
    )
    VALUES (
        p_connection_id,
        current_pool,
        'invalidated',
        jsonb_build_object('reason', p_reason)
    );
END;
$$;

-- ------------------------------------------------------------
-- Idle connection maintenance
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION maintain_connection_pool(
    p_pool_id BIGINT
)
RETURNS INTEGER
LANGUAGE plpgsql
AS $$
DECLARE
    idle_limit INTEGER;
    lifetime_limit INTEGER;
    affected INTEGER;
BEGIN
    SELECT idle_timeout_seconds, max_lifetime_seconds
    INTO idle_limit, lifetime_limit
    FROM connection_pools
    WHERE pool_id = p_pool_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Unknown pool';
    END IF;

    UPDATE managed_connections
    SET
        state = 'closed',
        health = 'unhealthy'
    WHERE pool_id = p_pool_id
      AND state = 'idle'
      AND (
          health <> 'healthy'
          OR last_used_at <
             NOW() - make_interval(secs => idle_limit)
          OR created_at <
             NOW() - make_interval(secs => lifetime_limit)
      );

    GET DIAGNOSTICS affected = ROW_COUNT;

    INSERT INTO connection_events(
        pool_id,
        event_type,
        event_details
    )
    VALUES (
        p_pool_id,
        'expired',
        jsonb_build_object(
            'connections_closed', affected
        )
    );

    RETURN affected;
END;
$$;

-- ------------------------------------------------------------
-- Reporting views
-- ------------------------------------------------------------

CREATE VIEW pool_utilization AS
SELECT
    p.pool_id,
    p.pool_name,
    p.max_size,
    COUNT(c.connection_id) FILTER (
        WHERE c.state = 'idle'
    ) AS idle_connections,
    COUNT(c.connection_id) FILTER (
        WHERE c.state = 'active'
    ) AS active_connections,
    COUNT(c.connection_id) FILTER (
        WHERE c.state IN ('failed', 'closed')
    ) AS unusable_connections,
    ROUND(
        100.0 *
        COUNT(c.connection_id) FILTER (
            WHERE c.state = 'active'
        ) / NULLIF(p.max_size, 0),
        2
    ) AS utilization_percentage
FROM connection_pools p
LEFT JOIN managed_connections c
    ON c.pool_id = p.pool_id
GROUP BY p.pool_id, p.pool_name, p.max_size;

CREATE VIEW connection_request_report AS
SELECT
    p.pool_name,
    COUNT(*) AS total_requests,
    COUNT(*) FILTER (
        WHERE r.allocation_status = 'allocated'
    ) AS allocated_requests,
    COUNT(*) FILTER (
        WHERE r.allocation_status = 'rejected'
    ) AS rejected_requests,
    COUNT(*) FILTER (
        WHERE r.allocation_status = 'released'
    ) AS released_requests,
    ROUND(
        AVG(r.wait_duration_ms),
        2
    ) AS average_wait_ms
FROM connection_requests r
JOIN connection_pools p
    ON p.pool_id = r.pool_id
GROUP BY p.pool_id, p.pool_name;

-- ------------------------------------------------------------
-- Pool capacity evaluation
-- ------------------------------------------------------------

CREATE OR REPLACE FUNCTION evaluate_pool_capacity(
    p_pool_id BIGINT
)
RETURNS TABLE (
    pool_name VARCHAR,
    configured_max INTEGER,
    active_count BIGINT,
    idle_count BIGINT,
    available_capacity BIGINT,
    capacity_status TEXT
)
LANGUAGE sql
STABLE
AS $$
    SELECT
        p.pool_name::VARCHAR,
        p.max_size,
        COUNT(c.connection_id) FILTER (
            WHERE c.state = 'active'
        ),
        COUNT(c.connection_id) FILTER (
            WHERE c.state = 'idle'
        ),
        GREATEST(
            p.max_size -
            COUNT(c.connection_id) FILTER (
                WHERE c.state IN ('active', 'idle')
            ),
            0
        ),
        CASE
            WHEN NOT p.enabled THEN 'DISABLED'
            WHEN COUNT(c.connection_id) FILTER (
                WHERE c.state = 'active'
            ) >= p.max_size THEN 'EXHAUSTED'
            ELSE 'AVAILABLE'
        END
    FROM connection_pools p
    LEFT JOIN managed_connections c
        ON c.pool_id = p.pool_id
    WHERE p.pool_id = p_pool_id
    GROUP BY p.pool_id, p.pool_name, p.max_size, p.enabled;
$$;

-- ------------------------------------------------------------
-- Seed operational data
-- ------------------------------------------------------------

INSERT INTO database_servers (
    server_name,
    host_name,
    port,
    database_name,
    max_connections,
    reserved_connections
)
VALUES
    (
        'production-primary',
        'db-primary.internal',
        5432,
        'production',
        100,
        10
    ),
    (
        'analytics-primary',
        'db-analytics.internal',
        5432,
        'analytics',
        80,
        5
    );

INSERT INTO applications (
    application_name,
    application_role
)
VALUES
    ('inventory-api', 'inventory_reader'),
    ('analytics-service', 'analytics_reader'),
    ('reporting-service', 'reporting_reader');

INSERT INTO application_server_access (
    application_id,
    server_id,
    authorized
)
SELECT
    a.application_id,
    s.server_id,
    TRUE
FROM applications a
CROSS JOIN database_servers s
WHERE
    (
        a.application_name = 'inventory-api'
        AND s.server_name = 'production-primary'
    )
    OR
    (
        a.application_name = 'analytics-service'
        AND s.server_name = 'analytics-primary'
    )
    OR
    (
        a.application_name = 'reporting-service'
        AND s.server_name = 'production-primary'
    );

INSERT INTO connection_pools (
    pool_name,
    server_id,
    application_id,
    min_size,
    max_size,
    acquire_timeout_ms,
    idle_timeout_seconds,
    max_lifetime_seconds
)
SELECT
    'inventory-pool',
    s.server_id,
    a.application_id,
    2,
    20,
    2000,
    60,
    300
FROM database_servers s
JOIN applications a
    ON a.application_name = 'inventory-api'
WHERE s.server_name = 'production-primary';

INSERT INTO connection_pools (
    pool_name,
    server_id,
    application_id,
    min_size,
    max_size
)
SELECT
    'analytics-pool',
    s.server_id,
    a.application_id,
    2,
    15
FROM database_servers s
JOIN applications a
    ON a.application_name = 'analytics-service'
WHERE s.server_name = 'analytics-primary';

INSERT INTO connection_policies (
    server_id,
    policy_name,
    maximum_application_connections,
    maximum_waiting_requests
)
SELECT
    server_id,
    'production-capacity-policy',
    90,
    100
FROM database_servers
WHERE server_name = 'production-primary';

-- ------------------------------------------------------------
-- Create initial connections
-- ------------------------------------------------------------

DO $$
DECLARE
    inventory_pool_id BIGINT;
    analytics_pool_id BIGINT;
    i INTEGER;
BEGIN
    SELECT pool_id
    INTO inventory_pool_id
    FROM connection_pools
    WHERE pool_name = 'inventory-pool';

    SELECT pool_id
    INTO analytics_pool_id
    FROM connection_pools
    WHERE pool_name = 'analytics-pool';

    FOR i IN 1..3 LOOP
        PERFORM create_managed_connection(
            inventory_pool_id
        );
    END LOOP;

    FOR i IN 1..2 LOOP
        PERFORM create_managed_connection(
            analytics_pool_id
        );
    END LOOP;
END;
$$;

-- ------------------------------------------------------------
-- Successful acquisition and release demonstration
-- ------------------------------------------------------------

DO $$
DECLARE
    pool_id_value BIGINT;
    application_id_value BIGINT;
    connection_id_value BIGINT;
BEGIN
    SELECT p.pool_id, p.application_id
    INTO pool_id_value, application_id_value
    FROM connection_pools p
    WHERE p.pool_name = 'inventory-pool';

    connection_id_value := acquire_connection(
        pool_id_value,
        application_id_value
    );

    PERFORM release_connection(connection_id_value);
END;
$$;

-- ------------------------------------------------------------
-- Failure-case demonstration
-- Invalid application requests are isolated from valid data.
-- ------------------------------------------------------------

DO $$
DECLARE
    pool_id_value BIGINT;
    invalid_application BIGINT;
BEGIN
    SELECT pool_id
    INTO pool_id_value
    FROM connection_pools
    WHERE pool_name = 'inventory-pool';

    SELECT application_id
    INTO invalid_application
    FROM applications
    WHERE application_name = 'analytics-service';

    BEGIN
        INSERT INTO connection_requests(
            pool_id,
            application_id
        )
        VALUES (
            pool_id_value,
            invalid_application
        );

    EXCEPTION WHEN OTHERS THEN
        RAISE NOTICE
            'Expected ownership validation failure: %',
            SQLERRM;
    END;
END;
$$;

-- ------------------------------------------------------------
-- Example connection utilization and request reports
-- ------------------------------------------------------------

SELECT *
FROM pool_utilization
ORDER BY pool_name;

SELECT *
FROM connection_request_report
ORDER BY pool_name;

SELECT *
FROM evaluate_pool_capacity(
    (
        SELECT pool_id
        FROM connection_pools
        WHERE pool_name = 'inventory-pool'
    )
);

-- ------------------------------------------------------------
-- Operational capacity diagnostics
-- ------------------------------------------------------------

SELECT
    s.server_name,
    s.max_connections,
    s.reserved_connections,
    COALESCE(SUM(p.max_size), 0) AS configured_pool_capacity,
    s.max_connections
        - s.reserved_connections
        - COALESCE(SUM(p.max_size), 0)
        AS remaining_configurable_capacity
FROM database_servers s
LEFT JOIN connection_pools p
    ON p.server_id = s.server_id
   AND p.enabled = TRUE
GROUP BY
    s.server_id,
    s.server_name,
    s.max_connections,
    s.reserved_connections
ORDER BY s.server_name;

-- ------------------------------------------------------------
-- Event history
-- ------------------------------------------------------------

SELECT
    e.event_id,
    p.pool_name,
    e.connection_id,
    e.event_type,
    e.event_details,
    e.recorded_at
FROM connection_events e
JOIN connection_pools p
    ON p.pool_id = e.pool_id
ORDER BY e.recorded_at DESC;

COMMIT;

-- ============================================================
-- Production deployment notes:
-- 1. Pool metadata represents application-side logical state.
-- 2. It does not create actual PostgreSQL network sessions.
-- 3. Real deployments must enforce backend limits at PostgreSQL
--    and at the application connection-pool layer.
-- 4. Use separate database roles and least-privilege grants.
-- 5. Do not store passwords, tokens or connection strings here.
-- 6. Acquire and release operations should run in transactions.
-- 7. Configure connection timeouts at both client and server.
-- 8. Monitor idle-in-transaction sessions independently.
-- ============================================================
