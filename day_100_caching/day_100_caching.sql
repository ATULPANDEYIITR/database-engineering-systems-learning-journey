/*
===============================================================================
CACHING SYSTEMS: POSTGRESQL DATABASE CACHE AND REDIS INTEGRATION MODEL
===============================================================================

PostgreSQL is the persistent source of truth.

This schema models:
1. Persistent business records.
2. Database-backed cache entries.
3. Application cache metadata.
4. Redis-style key/value storage.
5. TTL and expiration.
6. Cache namespaces.
7. Version-based invalidation.
8. Write-through workflows.
9. Write-behind outbox events.
10. Cache metrics.
11. Cache invalidation triggers.
12. Reporting and cache effectiveness.

Database cache entries are not a replacement for Redis.
A database-backed cache is useful for persistence, auditing,
and transactional workflows. Redis is generally better suited
to high-throughput, low-latency cache operations.
===============================================================================
*/

BEGIN;

CREATE SCHEMA IF NOT EXISTS caching;

SET search_path TO caching, public;

-- ============================================================================
-- 1. ENUM TYPES
-- ============================================================================

CREATE TYPE cache_policy AS ENUM (
    'LRU',
    'FIFO',
    'TTL_ONLY'
);

CREATE TYPE cache_pattern AS ENUM (
    'CACHE_ASIDE',
    'READ_THROUGH',
    'WRITE_THROUGH',
    'WRITE_BEHIND'
);

CREATE TYPE cache_event_type AS ENUM (
    'SET',
    'DELETE',
    'INVALIDATE',
    'EXPIRE',
    'FLUSH'
);

CREATE TYPE cache_event_status AS ENUM (
    'PENDING',
    'PROCESSING',
    'COMPLETED',
    'FAILED'
);

-- ============================================================================
-- 2. PERSISTENT BUSINESS TABLES
-- ============================================================================

CREATE TABLE IF NOT EXISTS products (
    product_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    sku VARCHAR(100) NOT NULL UNIQUE,

    product_name VARCHAR(200) NOT NULL,

    price NUMERIC(14, 2) NOT NULL
        CHECK (price >= 0),

    quantity INTEGER NOT NULL DEFAULT 0
        CHECK (quantity >= 0),

    version BIGINT NOT NULL DEFAULT 1
        CHECK (version > 0),

    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    CHECK (LENGTH(TRIM(product_name)) > 0)
);

CREATE INDEX IF NOT EXISTS idx_products_updated_at
    ON products(updated_at DESC);

CREATE INDEX IF NOT EXISTS idx_products_name
    ON products(product_name);

INSERT INTO products (
    sku,
    product_name,
    price,
    quantity
)
VALUES
    ('LAP-101', 'Laptop', 75000.00, 20),
    ('MON-102', 'Monitor', 18000.00, 50),
    ('KEY-103', 'Keyboard', 2500.00, 100),
    ('MOU-104', 'Mouse', 900.00, 200)
ON CONFLICT (sku) DO NOTHING;

-- ============================================================================
-- 3. CACHE CONFIGURATION
-- ============================================================================

CREATE TABLE IF NOT EXISTS cache_configurations (
    configuration_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    namespace VARCHAR(100) NOT NULL UNIQUE,

    pattern cache_pattern NOT NULL,

    eviction_policy cache_policy NOT NULL DEFAULT 'LRU',

    max_entries INTEGER NOT NULL DEFAULT 10000
        CHECK (max_entries > 0),

    default_ttl_seconds INTEGER NOT NULL DEFAULT 300
        CHECK (default_ttl_seconds > 0),

    enabled BOOLEAN NOT NULL DEFAULT TRUE,

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

INSERT INTO cache_configurations (
    namespace,
    pattern,
    eviction_policy,
    max_entries,
    default_ttl_seconds
)
VALUES
    ('products', 'CACHE_ASIDE', 'LRU', 5000, 300),
    ('sessions', 'READ_THROUGH', 'LRU', 10000, 900),
    ('analytics', 'WRITE_BEHIND', 'TTL_ONLY', 2000, 60),
    ('settings', 'WRITE_THROUGH', 'FIFO', 1000, 1800)
ON CONFLICT (namespace) DO NOTHING;

-- ============================================================================
-- 4. DATABASE-BACKED CACHE
-- ============================================================================

CREATE TABLE IF NOT EXISTS database_cache (
    cache_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    namespace VARCHAR(100) NOT NULL
        REFERENCES cache_configurations(namespace),

    cache_key VARCHAR(512) NOT NULL,

    cache_value JSONB NOT NULL,

    source_version BIGINT NOT NULL DEFAULT 1
        CHECK (source_version > 0),

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    expires_at TIMESTAMPTZ,

    last_accessed_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    access_count BIGINT NOT NULL DEFAULT 0
        CHECK (access_count >= 0),

    UNIQUE(namespace, cache_key),

    CHECK (
        expires_at IS NULL OR
        expires_at > created_at
    )
);

CREATE INDEX IF NOT EXISTS idx_database_cache_expiration
    ON database_cache(expires_at)
    WHERE expires_at IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_database_cache_access
    ON database_cache(namespace, last_accessed_at);

CREATE INDEX IF NOT EXISTS idx_database_cache_key
    ON database_cache(cache_key);

-- ============================================================================
-- 5. APPLICATION CACHE METADATA
-- ============================================================================

CREATE TABLE IF NOT EXISTS application_cache_metadata (
    metadata_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    application_name VARCHAR(150) NOT NULL,

    namespace VARCHAR(100) NOT NULL,

    cache_key VARCHAR(512) NOT NULL,

    cache_version BIGINT NOT NULL DEFAULT 1,

    last_synchronized_at TIMESTAMPTZ,

    invalidated BOOLEAN NOT NULL DEFAULT FALSE,

    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    UNIQUE (
        application_name,
        namespace,
        cache_key
    )
);

CREATE INDEX IF NOT EXISTS idx_application_cache_invalidated
    ON application_cache_metadata(invalidated, updated_at);

-- ============================================================================
-- 6. REDIS-STYLE CACHE REGISTRY
-- ============================================================================

/*
This table represents a Redis-style key/value model for relational
demonstration and persistence. It does not implement the Redis protocol.
*/

CREATE TABLE IF NOT EXISTS redis_cache_registry (
    redis_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    namespace VARCHAR(100) NOT NULL,

    redis_key VARCHAR(512) NOT NULL,

    value JSONB NOT NULL,

    value_type VARCHAR(30) NOT NULL DEFAULT 'JSON'
        CHECK (
            value_type IN (
                'STRING',
                'JSON',
                'COUNTER',
                'HASH'
            )
        ),

    ttl_seconds INTEGER
        CHECK (ttl_seconds IS NULL OR ttl_seconds > 0),

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    expires_at TIMESTAMPTZ,

    version BIGINT NOT NULL DEFAULT 1,

    UNIQUE(namespace, redis_key)
);

CREATE INDEX IF NOT EXISTS idx_redis_registry_expiry
    ON redis_cache_registry(expires_at)
    WHERE expires_at IS NOT NULL;

-- ============================================================================
-- 7. CACHE EVENTS AND WRITE-BEHIND OUTBOX
-- ============================================================================

CREATE TABLE IF NOT EXISTS cache_events (
    event_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    event_type cache_event_type NOT NULL,

    namespace VARCHAR(100) NOT NULL,

    cache_key VARCHAR(512) NOT NULL,

    payload JSONB,

    status cache_event_status NOT NULL DEFAULT 'PENDING',

    retry_count INTEGER NOT NULL DEFAULT 0
        CHECK (retry_count >= 0),

    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),

    processed_at TIMESTAMPTZ,

    last_error TEXT
);

CREATE INDEX IF NOT EXISTS idx_cache_events_pending
    ON cache_events(status, created_at)
    WHERE status IN ('PENDING', 'FAILED');

CREATE INDEX IF NOT EXISTS idx_cache_events_key
    ON cache_events(namespace, cache_key, created_at DESC);

-- ============================================================================
-- 8. CACHE METRICS
-- ============================================================================

CREATE TABLE IF NOT EXISTS cache_metrics (
    metric_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    namespace VARCHAR(100) NOT NULL,

    hit_count BIGINT NOT NULL DEFAULT 0
        CHECK (hit_count >= 0),

    miss_count BIGINT NOT NULL DEFAULT 0
        CHECK (miss_count >= 0),

    write_count BIGINT NOT NULL DEFAULT 0
        CHECK (write_count >= 0),

    eviction_count BIGINT NOT NULL DEFAULT 0
        CHECK (eviction_count >= 0),

    expiration_count BIGINT NOT NULL DEFAULT 0
        CHECK (expiration_count >= 0),

    recorded_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_cache_metrics_namespace
    ON cache_metrics(namespace, recorded_at DESC);

-- ============================================================================
-- 9. CACHE READ FUNCTION
-- ============================================================================

CREATE OR REPLACE FUNCTION cache_get(
    p_namespace VARCHAR,
    p_key VARCHAR
)
RETURNS JSONB
LANGUAGE plpgsql
AS $$
DECLARE
    result JSONB;
BEGIN
    IF p_namespace IS NULL OR LENGTH(TRIM(p_namespace)) = 0 THEN
        RAISE EXCEPTION 'Namespace cannot be empty';
    END IF;

    IF p_key IS NULL OR LENGTH(TRIM(p_key)) = 0 THEN
        RAISE EXCEPTION 'Cache key cannot be empty';
    END IF;

    UPDATE database_cache
    SET
        last_accessed_at = NOW(),
        access_count = access_count + 1
    WHERE namespace = p_namespace
      AND cache_key = p_key
      AND (
          expires_at IS NULL OR
          expires_at > NOW()
      )
    RETURNING cache_value INTO result;

    IF result IS NULL THEN
        UPDATE cache_metrics
        SET miss_count = miss_count + 1
        WHERE namespace = p_namespace;

        RETURN NULL;
    END IF;

    UPDATE cache_metrics
    SET hit_count = hit_count + 1
    WHERE namespace = p_namespace;

    RETURN result;
END;
$$;

-- ============================================================================
-- 10. CACHE WRITE FUNCTION
-- ============================================================================

CREATE OR REPLACE FUNCTION cache_set(
    p_namespace VARCHAR,
    p_key VARCHAR,
    p_value JSONB,
    p_ttl_seconds INTEGER DEFAULT 300,
    p_source_version BIGINT DEFAULT 1
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    result_id BIGINT;
BEGIN
    IF p_namespace IS NULL OR LENGTH(TRIM(p_namespace)) = 0 THEN
        RAISE EXCEPTION 'Namespace cannot be empty';
    END IF;

    IF p_key IS NULL OR LENGTH(TRIM(p_key)) = 0 THEN
        RAISE EXCEPTION 'Cache key cannot be empty';
    END IF;

    IF p_value IS NULL THEN
        RAISE EXCEPTION 'Cache value cannot be null';
    END IF;

    IF p_ttl_seconds IS NOT NULL AND p_ttl_seconds <= 0 THEN
        RAISE EXCEPTION 'TTL must be positive or NULL';
    END IF;

    IF p_source_version <= 0 THEN
        RAISE EXCEPTION 'Source version must be positive';
    END IF;

    INSERT INTO database_cache (
        namespace,
        cache_key,
        cache_value,
        source_version,
        created_at,
        expires_at
    )
    VALUES (
        p_namespace,
        p_key,
        p_value,
        p_source_version,
        NOW(),
        CASE
            WHEN p_ttl_seconds IS NULL THEN NULL
            ELSE NOW() + MAKE_INTERVAL(secs => p_ttl_seconds)
        END
    )
    ON CONFLICT(namespace, cache_key)
    DO UPDATE SET
        cache_value = EXCLUDED.cache_value,
        source_version = EXCLUDED.source_version,
        created_at = NOW(),
        expires_at = EXCLUDED.expires_at,
        last_accessed_at = NOW(),
        access_count = 0
    RETURNING cache_id INTO result_id;

    UPDATE cache_metrics
    SET write_count = write_count + 1
    WHERE namespace = p_namespace;

    RETURN result_id;
END;
$$;

-- ============================================================================
-- 11. CACHE INVALIDATION FUNCTION
-- ============================================================================

CREATE OR REPLACE FUNCTION cache_invalidate(
    p_namespace VARCHAR,
    p_key VARCHAR
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    deleted_count INTEGER;
BEGIN
    DELETE FROM database_cache
    WHERE namespace = p_namespace
      AND cache_key = p_key;

    GET DIAGNOSTICS deleted_count = ROW_COUNT;

    UPDATE application_cache_metadata
    SET
        invalidated = TRUE,
        updated_at = NOW()
    WHERE namespace = p_namespace
      AND cache_key = p_key;

    INSERT INTO cache_events (
        event_type,
        namespace,
        cache_key,
        status
    )
    VALUES (
        'INVALIDATE',
        p_namespace,
        p_key,
        'PENDING'
    );

    RETURN deleted_count > 0;
END;
$$;

-- ============================================================================
-- 12. CACHE EXPIRATION PROCEDURE
-- ============================================================================

CREATE OR REPLACE PROCEDURE cleanup_expired_cache()
LANGUAGE plpgsql
AS $$
DECLARE
    removed_count INTEGER;
BEGIN
    WITH expired AS (
        DELETE FROM database_cache
        WHERE expires_at IS NOT NULL
          AND expires_at <= NOW()
        RETURNING namespace, cache_key
    ),
    logged AS (
        INSERT INTO cache_events (
            event_type,
            namespace,
            cache_key,
            status
        )
        SELECT
            'EXPIRE',
            namespace,
            cache_key,
            'COMPLETED'
        FROM expired
        RETURNING namespace
    )
    SELECT COUNT(*) INTO removed_count
    FROM logged;

    RAISE NOTICE 'Expired cache entries removed: %', removed_count;

    UPDATE cache_metrics metric
    SET expiration_count = expiration_count + counts.total
    FROM (
        SELECT namespace, COUNT(*) AS total
        FROM cache_events
        WHERE event_type = 'EXPIRE'
          AND created_at >= NOW() - INTERVAL '1 minute'
        GROUP BY namespace
    ) counts
    WHERE metric.namespace = counts.namespace;
END;
$$;

-- ============================================================================
-- 13. WRITE-BEHIND OUTBOX FUNCTION
-- ============================================================================

CREATE OR REPLACE FUNCTION enqueue_write_behind(
    p_namespace VARCHAR,
    p_key VARCHAR,
    p_payload JSONB
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    event_identifier BIGINT;
BEGIN
    IF p_payload IS NULL THEN
        RAISE EXCEPTION 'Write-behind payload cannot be NULL';
    END IF;

    INSERT INTO cache_events (
        event_type,
        namespace,
        cache_key,
        payload,
        status
    )
    VALUES (
        'SET',
        p_namespace,
        p_key,
        p_payload,
        'PENDING'
    )
    RETURNING event_id INTO event_identifier;

    RETURN event_identifier;
END;
$$;

-- ============================================================================
-- 14. PRODUCT CHANGE INVALIDATION TRIGGER
-- ============================================================================

CREATE OR REPLACE FUNCTION invalidate_product_cache()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    affected_sku VARCHAR(100);
BEGIN
    IF TG_OP = 'DELETE' THEN
        affected_sku := OLD.sku;
    ELSE
        affected_sku := NEW.sku;
    END IF;

    DELETE FROM database_cache
    WHERE namespace = 'products'
      AND cache_key = 'sku:' || affected_sku;

    UPDATE application_cache_metadata
    SET
        invalidated = TRUE,
        updated_at = NOW()
    WHERE namespace = 'products'
      AND cache_key = 'sku:' || affected_sku;

    INSERT INTO cache_events (
        event_type,
        namespace,
        cache_key,
        status
    )
    VALUES (
        'INVALIDATE',
        'products',
        'sku:' || affected_sku,
        'PENDING'
    );

    RETURN CASE
        WHEN TG_OP = 'DELETE' THEN OLD
        ELSE NEW
    END;
END;
$$;

DROP TRIGGER IF EXISTS trg_product_cache_invalidation
    ON products;

CREATE TRIGGER trg_product_cache_invalidation
AFTER UPDATE OR DELETE ON products
FOR EACH ROW
EXECUTE FUNCTION invalidate_product_cache();

-- ============================================================================
-- 15. DATABASE CACHE VIEW
-- ============================================================================

CREATE OR REPLACE VIEW active_cache_entries AS
SELECT
    cache_id,
    namespace,
    cache_key,
    cache_value,
    source_version,
    created_at,
    expires_at,
    last_accessed_at,
    access_count,
    CASE
        WHEN expires_at IS NULL THEN 'NO_EXPIRATION'
        WHEN expires_at <= NOW() THEN 'EXPIRED'
        ELSE 'ACTIVE'
    END AS cache_status
FROM database_cache
WHERE expires_at IS NULL
   OR expires_at > NOW();

-- ============================================================================
-- 16. CACHE EFFECTIVENESS REPORT
-- ============================================================================

CREATE OR REPLACE VIEW cache_effectiveness AS
SELECT
    namespace,
    SUM(hit_count) AS total_hits,
    SUM(miss_count) AS total_misses,
    SUM(write_count) AS total_writes,
    SUM(eviction_count) AS total_evictions,
    SUM(expiration_count) AS total_expirations,
    ROUND(
        100.0 * SUM(hit_count) /
        NULLIF(SUM(hit_count) + SUM(miss_count), 0),
        2
    ) AS hit_rate_percentage
FROM cache_metrics
GROUP BY namespace;

-- ============================================================================
-- 17. SAMPLE CACHE RECORDS
-- ============================================================================

INSERT INTO cache_metrics (
    namespace,
    hit_count,
    miss_count,
    write_count,
    eviction_count,
    expiration_count
)
VALUES
    ('products', 900, 100, 250, 15, 20),
    ('sessions', 1800, 200, 300, 10, 50),
    ('analytics', 400, 600, 500, 30, 100),
    ('settings', 950, 50, 120, 2, 5);

INSERT INTO database_cache (
    namespace,
    cache_key,
    cache_value,
    source_version,
    expires_at
)
VALUES
(
    'products',
    'sku:LAP-101',
    '{"sku":"LAP-101","name":"Laptop","price":75000.00}',
    1,
    NOW() + INTERVAL '5 minutes'
),
(
    'products',
    'sku:MON-102',
    '{"sku":"MON-102","name":"Monitor","price":18000.00}',
    1,
    NOW() + INTERVAL '5 minutes'
),
(
    'settings',
    'application:theme',
    '{"theme":"dark","language":"en"}',
    1,
    NOW() + INTERVAL '30 minutes'
),
(
    'analytics',
    'report:expired',
    '{"report":"old"}',
    1,
    NOW() - INTERVAL '5 minutes'
)
ON CONFLICT(namespace, cache_key)
DO UPDATE SET
    cache_value = EXCLUDED.cache_value,
    source_version = EXCLUDED.source_version,
    created_at = NOW(),
    expires_at = EXCLUDED.expires_at;

-- ============================================================================
-- 18. APPLICATION CACHE METADATA RECORDS
-- ============================================================================

INSERT INTO application_cache_metadata (
    application_name,
    namespace,
    cache_key,
    cache_version,
    last_synchronized_at
)
VALUES
(
    'catalog-api',
    'products',
    'sku:LAP-101',
    1,
    NOW()
),
(
    'catalog-api',
    'products',
    'sku:MON-102',
    1,
    NOW()
)
ON CONFLICT(application_name, namespace, cache_key)
DO NOTHING;

-- ============================================================================
-- 19. REDIS-STYLE REGISTRY RECORDS
-- ============================================================================

INSERT INTO redis_cache_registry (
    namespace,
    redis_key,
    value,
    value_type,
    ttl_seconds,
    expires_at
)
VALUES
(
    'sessions',
    'session:1001',
    '{"user_id":1001,"role":"admin"}',
    'JSON',
    900,
    NOW() + INTERVAL '15 minutes'
),
(
    'counters',
    'page:views',
    '1250',
    'COUNTER',
    NULL,
    NULL
),
(
    'settings',
    'feature:dark-mode',
    'true',
    'STRING',
    1800,
    NOW() + INTERVAL '30 minutes'
)
ON CONFLICT(namespace, redis_key)
DO UPDATE SET
    value = EXCLUDED.value,
    value_type = EXCLUDED.value_type,
    ttl_seconds = EXCLUDED.ttl_seconds,
    expires_at = EXCLUDED.expires_at,
    version = redis_cache_registry.version + 1;

-- ============================================================================
-- 20. CACHE-ASIDE TRANSACTION
-- ============================================================================

/*
The database remains authoritative.

The application normally performs:
1. Read application/Redis cache.
2. On miss, query PostgreSQL.
3. Populate cache.
4. Return the database result.

This transaction demonstrates database persistence and
transactional recording of an invalidation event.
*/

DO $$
DECLARE
    product_record RECORD;
BEGIN
    SELECT product_id, sku, product_name, price, version
    INTO product_record
    FROM products
    WHERE sku = 'LAP-101';

    IF FOUND THEN
        PERFORM cache_set(
            'products',
            'sku:' || product_record.sku,
            JSONB_BUILD_OBJECT(
                'id', product_record.product_id,
                'sku', product_record.sku,
                'name', product_record.product_name,
                'price', product_record.price
            ),
            300,
            product_record.version
        );
    END IF;
END;
$$;

-- ============================================================================
-- 21. WRITE-THROUGH TRANSACTION
-- ============================================================================

BEGIN;

WITH updated AS (
    UPDATE products
    SET
        price = 95000.00,
        version = version + 1,
        updated_at = NOW()
    WHERE sku = 'LAP-101'
    RETURNING *
)
SELECT
    product_id,
    sku,
    product_name,
    price,
    version
FROM updated;

/*
The product trigger invalidates the corresponding database-backed
and application-cache metadata in this same transaction.

The application should also publish the committed invalidation
event to Redis or other external cache infrastructure.
*/

COMMIT;

-- ============================================================================
-- 22. CACHE RETRIEVAL
-- ============================================================================

SELECT cache_get(
    'products',
    'sku:LAP-101'
) AS cached_product;

SELECT *
FROM active_cache_entries
ORDER BY namespace, last_accessed_at DESC;

-- ============================================================================
-- 23. CACHE WRITE
-- ============================================================================

SELECT cache_set(
    'products',
    'sku:KEY-103',
    '{"sku":"KEY-103","name":"Keyboard","price":2500}',
    300,
    1
) AS created_cache_id;

-- ============================================================================
-- 24. CACHE INVALIDATION
-- ============================================================================

SELECT cache_invalidate(
    'products',
    'sku:KEY-103'
) AS invalidation_success;

-- ============================================================================
-- 25. EXPIRED ENTRY CLEANUP
-- ============================================================================

CALL cleanup_expired_cache();

-- ============================================================================
-- 26. CACHE EVENT PROCESSING
-- ============================================================================

/*
FOR UPDATE SKIP LOCKED supports multiple workers processing
different events concurrently.

A worker must acknowledge successful external invalidation.
A failed event should be retried with bounded retry policies.
*/

BEGIN;

WITH selected_events AS (
    SELECT event_id
    FROM cache_events
    WHERE status IN ('PENDING', 'FAILED')
      AND retry_count < 5
    ORDER BY created_at
    LIMIT 20
    FOR UPDATE SKIP LOCKED
)
UPDATE cache_events event
SET
    status = 'PROCESSING',
    retry_count = retry_count + 1
FROM selected_events
WHERE event.event_id = selected_events.event_id
RETURNING
    event.event_id,
    event.event_type,
    event.namespace,
    event.cache_key,
    event.payload;

COMMIT;

-- ============================================================================
-- 27. CACHE EVENT COMPLETION EXAMPLE
-- ============================================================================

/*
A worker should execute this after the corresponding external
cache invalidation has succeeded.
*/

UPDATE cache_events
SET
    status = 'COMPLETED',
    processed_at = NOW(),
    last_error = NULL
WHERE status = 'PROCESSING'
  AND event_type = 'INVALIDATE'
  AND namespace = 'products'
  AND cache_key = 'sku:LAP-101';

-- ============================================================================
-- 28. CACHE ELIGIBILITY AND FRESHNESS EVALUATION
-- ============================================================================

/*
An entry is usable only when:
- It exists.
- It has not expired.
- Its source version matches the current persistent record.

Version comparison helps reject stale cache data.
*/

SELECT
    cache.namespace,
    cache.cache_key,
    cache.source_version AS cached_version,
    product.version AS database_version,
    cache.expires_at,
    CASE
        WHEN cache.expires_at IS NOT NULL
             AND cache.expires_at <= NOW()
            THEN 'EXPIRED'
        WHEN product.version IS NULL
            THEN 'SOURCE_MISSING'
        WHEN cache.source_version <> product.version
            THEN 'STALE_VERSION'
        ELSE 'FRESH'
    END AS freshness_status
FROM database_cache cache
LEFT JOIN products product
    ON cache.namespace = 'products'
   AND cache.cache_key = 'sku:' || product.sku;

-- ============================================================================
-- 29. AGGREGATION AND REPORTING
-- ============================================================================

SELECT *
FROM cache_effectiveness
ORDER BY hit_rate_percentage DESC NULLS LAST;

SELECT
    namespace,
    COUNT(*) AS active_entries,
    SUM(access_count) AS total_accesses,
    ROUND(
        AVG(access_count),
        2
    ) AS average_access_count
FROM database_cache
WHERE expires_at IS NULL
   OR expires_at > NOW()
GROUP BY namespace
ORDER BY active_entries DESC;

SELECT
    status,
    COUNT(*) AS event_count
FROM cache_events
GROUP BY status
ORDER BY event_count DESC;

-- ============================================================================
-- 30. VALIDATION QUERIES
-- ============================================================================

-- Detect expired records not yet removed.
SELECT
    namespace,
    cache_key,
    expires_at
FROM database_cache
WHERE expires_at <= NOW();

-- Detect invalidated application-cache metadata.
SELECT
    application_name,
    namespace,
    cache_key,
    updated_at
FROM application_cache_metadata
WHERE invalidated = TRUE;

-- Detect repeated cache event failures.
SELECT
    event_id,
    namespace,
    cache_key,
    retry_count,
    last_error
FROM cache_events
WHERE status = 'FAILED'
   OR retry_count >= 5
ORDER BY created_at DESC;

-- Detect excessive cache misses.
SELECT
    namespace,
    SUM(hit_count) AS hits,
    SUM(miss_count) AS misses,
    ROUND(
        100.0 * SUM(miss_count) /
        NULLIF(SUM(hit_count) + SUM(miss_count), 0),
        2
    ) AS miss_percentage
FROM cache_metrics
GROUP BY namespace
ORDER BY miss_percentage DESC;

-- ============================================================================
-- 31. TRANSACTIONAL FAILURE DEMONSTRATION
-- ============================================================================

/*
This block intentionally raises an exception.
The exception is caught in a subtransaction, so the failed
operation does not leave a partially inserted cache record.
*/

DO $$
BEGIN
    BEGIN
        PERFORM cache_set(
            'products',
            'invalid:example',
            '{"example":true}',
            -10,
            1
        );

    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE
                'Expected cache validation failure: %',
                SQLERRM;
    END;
END;
$$;

-- ============================================================================
-- 32. FINAL DATABASE STATE
-- ============================================================================

SELECT
    'products' AS section,
    COUNT(*)::BIGINT AS record_count
FROM products

UNION ALL

SELECT
    'database_cache',
    COUNT(*)::BIGINT
FROM database_cache

UNION ALL

SELECT
    'redis_registry',
    COUNT(*)::BIGINT
FROM redis_cache_registry

UNION ALL

SELECT
    'cache_events',
    COUNT(*)::BIGINT
FROM cache_events

UNION ALL

SELECT
    'cache_metrics',
    COUNT(*)::BIGINT
FROM cache_metrics;

COMMIT;

/*
PRODUCTION SECURITY AND OPERATIONAL NOTES:

1. Do not expose database_cache as a public cache API.
2. Use parameterized SQL for application access.
3. Restrict namespace access through database roles.
4. Use Redis authentication and TLS.
5. Avoid storing passwords, access tokens, or sensitive data
   in ordinary cache namespaces.
6. Apply expiration and memory limits.
7. Use transactional outbox processing for external invalidation.
8. Use idempotent event consumers.
9. Monitor hit rates, miss rates, evictions, latency, and memory.
10. Use bounded retries and dead-letter handling.
11. Use source versions to detect stale cache entries.
12. Do not assume PostgreSQL transactions can atomically commit
    changes to an independent Redis instance.
*/
