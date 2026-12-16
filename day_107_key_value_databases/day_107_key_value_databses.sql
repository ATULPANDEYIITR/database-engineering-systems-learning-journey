/*
 * KEY-VALUE DATABASE
 * Architecture and Access Patterns
 *
 * PostgreSQL implementation.
 *
 * Features:
 * 1. SET / UPSERT
 * 2. GET
 * 3. DELETE
 * 4. EXISTS
 * 5. SET IF ABSENT
 * 6. COMPARE AND SET
 * 7. TTL expiration
 * 8. Prefix-based retrieval
 * 9. Pagination
 * 10. Expired-entry cleanup
 *
 * Requires PostgreSQL 14+.
 */

BEGIN;

CREATE SCHEMA IF NOT EXISTS kv_store;

CREATE TABLE IF NOT EXISTS kv_store.entries (
    key VARCHAR(512) PRIMARY KEY,
    value TEXT NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at TIMESTAMPTZ,

    CONSTRAINT valid_key
        CHECK (
            LENGTH(key) BETWEEN 1 AND 512
            AND POSITION(CHR(0) IN key) = 0
        ),

    CONSTRAINT valid_value_size
        CHECK (OCTET_LENGTH(value) <= 1048576),

    CONSTRAINT valid_expiration
        CHECK (
            expires_at IS NULL
            OR expires_at > created_at
        )
);

-- Supports efficient expiration cleanup.
CREATE INDEX IF NOT EXISTS idx_kv_entries_expires_at
ON kv_store.entries (expires_at)
WHERE expires_at IS NOT NULL;

-- Supports prefix queries and ordered key retrieval.
CREATE INDEX IF NOT EXISTS idx_kv_entries_key_pattern
ON kv_store.entries (key varchar_pattern_ops);

-- Main SET operation.
CREATE OR REPLACE FUNCTION kv_store.set_value(
    p_key TEXT,
    p_value TEXT,
    p_ttl_seconds DOUBLE PRECISION DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_key IS NULL
       OR LENGTH(p_key) NOT BETWEEN 1 AND 512 THEN
        RAISE EXCEPTION 'Invalid key';
    END IF;

    IF p_value IS NULL THEN
        RAISE EXCEPTION 'Value cannot be NULL';
    END IF;

    IF OCTET_LENGTH(p_value) > 1048576 THEN
        RAISE EXCEPTION 'Value exceeds 1 MB';
    END IF;

    IF p_ttl_seconds IS NOT NULL
       AND (
           p_ttl_seconds <= 0
           OR p_ttl_seconds = 'Infinity'::DOUBLE PRECISION
           OR p_ttl_seconds = 'NaN'::DOUBLE PRECISION
       ) THEN
        RAISE EXCEPTION 'TTL must be positive and finite';
    END IF;

    INSERT INTO kv_store.entries (
        key,
        value,
        created_at,
        updated_at,
        expires_at
    )
    VALUES (
        p_key,
        p_value,
        CURRENT_TIMESTAMP,
        CURRENT_TIMESTAMP,
        CASE
            WHEN p_ttl_seconds IS NULL THEN NULL
            ELSE CURRENT_TIMESTAMP
                 + p_ttl_seconds * INTERVAL '1 second'
        END
    )
    ON CONFLICT (key)
    DO UPDATE SET
        value = EXCLUDED.value,
        updated_at = CURRENT_TIMESTAMP,
        expires_at = EXCLUDED.expires_at;

END;
$$;

-- GET operation.
CREATE OR REPLACE FUNCTION kv_store.get_value(
    p_key TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
AS $$
DECLARE
    result TEXT;
BEGIN
    IF p_key IS NULL OR LENGTH(p_key) NOT BETWEEN 1 AND 512 THEN
        RAISE EXCEPTION 'Invalid key';
    END IF;

    DELETE FROM kv_store.entries
    WHERE key = p_key
      AND expires_at IS NOT NULL
      AND expires_at <= CURRENT_TIMESTAMP;

    SELECT value
    INTO result
    FROM kv_store.entries
    WHERE key = p_key
      AND (expires_at IS NULL OR expires_at > CURRENT_TIMESTAMP);

    RETURN result;
END;
$$;

-- EXISTS operation.
CREATE OR REPLACE FUNCTION kv_store.key_exists(
    p_key TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    result BOOLEAN;
BEGIN
    IF p_key IS NULL OR LENGTH(p_key) NOT BETWEEN 1 AND 512 THEN
        RAISE EXCEPTION 'Invalid key';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM kv_store.entries
        WHERE key = p_key
          AND (expires_at IS NULL OR expires_at > CURRENT_TIMESTAMP)
    )
    INTO result;

    RETURN result;
END;
$$;

-- DELETE operation.
CREATE OR REPLACE FUNCTION kv_store.delete_value(
    p_key TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    affected INTEGER;
BEGIN
    IF p_key IS NULL OR LENGTH(p_key) NOT BETWEEN 1 AND 512 THEN
        RAISE EXCEPTION 'Invalid key';
    END IF;

    DELETE FROM kv_store.entries
    WHERE key = p_key;

    GET DIAGNOSTICS affected = ROW_COUNT;

    RETURN affected > 0;
END;
$$;

-- SET IF ABSENT operation.
CREATE OR REPLACE FUNCTION kv_store.set_if_absent(
    p_key TEXT,
    p_value TEXT,
    p_ttl_seconds DOUBLE PRECISION DEFAULT NULL
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    inserted_count INTEGER;
BEGIN
    IF p_key IS NULL OR LENGTH(p_key) NOT BETWEEN 1 AND 512 THEN
        RAISE EXCEPTION 'Invalid key';
    END IF;

    IF p_value IS NULL OR OCTET_LENGTH(p_value) > 1048576 THEN
        RAISE EXCEPTION 'Invalid value';
    END IF;

    IF p_ttl_seconds IS NOT NULL
       AND (
           p_ttl_seconds <= 0
           OR p_ttl_seconds = 'Infinity'::DOUBLE PRECISION
           OR p_ttl_seconds = 'NaN'::DOUBLE PRECISION
       ) THEN
        RAISE EXCEPTION 'TTL must be positive and finite';
    END IF;

    INSERT INTO kv_store.entries (
        key,
        value,
        expires_at
    )
    VALUES (
        p_key,
        p_value,
        CASE
            WHEN p_ttl_seconds IS NULL THEN NULL
            ELSE CURRENT_TIMESTAMP
                 + p_ttl_seconds * INTERVAL '1 second'
        END
    )
    ON CONFLICT (key)
    DO UPDATE SET
        value = EXCLUDED.value,
        updated_at = CURRENT_TIMESTAMP,
        expires_at = EXCLUDED.expires_at
    WHERE kv_store.entries.expires_at IS NOT NULL
      AND kv_store.entries.expires_at <= CURRENT_TIMESTAMP;

    GET DIAGNOSTICS inserted_count = ROW_COUNT;

    RETURN inserted_count > 0;
END;
$$;

-- Atomic compare-and-set operation.
CREATE OR REPLACE FUNCTION kv_store.compare_and_set(
    p_key TEXT,
    p_expected TEXT,
    p_replacement TEXT
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    affected INTEGER;
BEGIN
    IF p_key IS NULL OR LENGTH(p_key) NOT BETWEEN 1 AND 512 THEN
        RAISE EXCEPTION 'Invalid key';
    END IF;

    IF p_expected IS NULL OR p_replacement IS NULL THEN
        RAISE EXCEPTION 'Comparison values cannot be NULL';
    END IF;

    IF OCTET_LENGTH(p_replacement) > 1048576 THEN
        RAISE EXCEPTION 'Replacement exceeds 1 MB';
    END IF;

    UPDATE kv_store.entries
    SET value = p_replacement,
        updated_at = CURRENT_TIMESTAMP
    WHERE key = p_key
      AND value = p_expected
      AND (expires_at IS NULL OR expires_at > CURRENT_TIMESTAMP);

    GET DIAGNOSTICS affected = ROW_COUNT;

    RETURN affected > 0;
END;
$$;

-- Prefix retrieval with deterministic pagination.
CREATE OR REPLACE FUNCTION kv_store.get_by_prefix(
    p_prefix TEXT,
    p_limit INTEGER DEFAULT 100,
    p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
    result_key VARCHAR(512),
    result_value TEXT
)
LANGUAGE plpgsql
AS $$
BEGIN
    IF p_prefix IS NULL THEN
        RAISE EXCEPTION 'Prefix cannot be NULL';
    END IF;

    IF p_limit < 0 OR p_limit > 10000 THEN
        RAISE EXCEPTION 'Limit must be between 0 and 10000';
    END IF;

    IF p_offset < 0 THEN
        RAISE EXCEPTION 'Offset cannot be negative';
    END IF;

    RETURN QUERY
    SELECT e.key, e.value
    FROM kv_store.entries AS e
    WHERE LEFT(e.key, LENGTH(p_prefix)) = p_prefix
      AND (e.expires_at IS NULL OR e.expires_at > CURRENT_TIMESTAMP)
    ORDER BY e.key
    LIMIT p_limit
    OFFSET p_offset;
END;
$$;

-- Cleanup expired entries.
CREATE OR REPLACE FUNCTION kv_store.cleanup_expired()
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    deleted_count BIGINT;
BEGIN
    DELETE FROM kv_store.entries
    WHERE expires_at IS NOT NULL
      AND expires_at <= CURRENT_TIMESTAMP;

    GET DIAGNOSTICS deleted_count = ROW_COUNT;

    RETURN deleted_count;
END;
$$;

-- Count active entries.
CREATE OR REPLACE FUNCTION kv_store.active_count()
RETURNS BIGINT
LANGUAGE sql
STABLE
AS $$
    SELECT COUNT(*)
    FROM kv_store.entries
    WHERE expires_at IS NULL
       OR expires_at > CURRENT_TIMESTAMP;
$$;

COMMIT;

-- ==========================================
-- EXECUTION AND VALIDATION
-- ==========================================

-- Insert records.
SELECT kv_store.set_value('user:101', 'Alice');
SELECT kv_store.set_value('user:102', 'Bob');

-- Read a record.
SELECT kv_store.get_value('user:101');

-- Check existence.
SELECT kv_store.key_exists('user:102');

-- Conditional insertion.
SELECT kv_store.set_if_absent('user:103', 'Charlie');

-- Compare-and-set.
SELECT kv_store.compare_and_set(
    'user:101',
    'Alice',
    'Updated Alice'
);

-- Insert an expiring session.
SELECT kv_store.set_value(
    'session:101',
    'active',
    60
);

-- Prefix query.
SELECT *
FROM kv_store.get_by_prefix('user:', 10, 0);

-- Delete a record.
SELECT kv_store.delete_value('user:102');

-- Active record count.
SELECT kv_store.active_count();

-- Expired record cleanup.
SELECT kv_store.cleanup_expired();

-- Verify remaining data.
SELECT key, value, expires_at
FROM kv_store.entries
ORDER BY key;
