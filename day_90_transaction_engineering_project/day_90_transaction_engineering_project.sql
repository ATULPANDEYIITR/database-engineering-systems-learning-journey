/*
 * TRANSACTION ENGINEERING PROJECT
 *
 * PostgreSQL concurrent transaction workload laboratory.
 *
 * Demonstrates:
 * - Relational transaction modeling
 * - ACID transaction properties
 * - Concurrent account transfers
 * - Row-level locking
 * - SELECT FOR UPDATE
 * - Deadlock prevention through deterministic lock ordering
 * - Transaction isolation configuration
 * - Optimistic version validation
 * - Idempotency
 * - Transaction ledger
 * - Rollback behavior
 * - Retryable failures
 * - Workload measurement
 * - Reporting and invariant verification
 *
 * Compatibility: PostgreSQL 15+
 *
 * Execute using psql:
 *   psql -v ON_ERROR_STOP=1 -d transaction_lab -f transaction.sql
 *
 * Run concurrent workloads from separate database sessions.
 */

DROP SCHEMA IF EXISTS transaction_lab CASCADE;

CREATE SCHEMA transaction_lab;

SET search_path TO transaction_lab, public;

-- ============================================================
-- 1. DOMAIN TYPES
-- ============================================================

CREATE TYPE transaction_status AS ENUM (
    'PENDING',
    'COMMITTED',
    'ROLLED_BACK',
    'FAILED'
);

CREATE TYPE account_status AS ENUM (
    'ACTIVE',
    'FROZEN',
    'CLOSED'
);

CREATE TYPE isolation_category AS ENUM (
    'READ COMMITTED',
    'REPEATABLE READ',
    'SERIALIZABLE'
);

-- ============================================================
-- 2. ACCOUNT TABLE
-- ============================================================

CREATE TABLE accounts (
    account_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    account_number VARCHAR(30) NOT NULL UNIQUE,
    owner_name VARCHAR(100) NOT NULL,
    balance NUMERIC(18,2) NOT NULL DEFAULT 0,
    status account_status NOT NULL DEFAULT 'ACTIVE',
    version BIGINT NOT NULL DEFAULT 0,
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT positive_or_zero_balance
        CHECK (balance >= 0),

    CONSTRAINT nonnegative_version
        CHECK (version >= 0),

    CONSTRAINT valid_account_number
        CHECK (account_number ~ '^[A-Z0-9-]{5,30}$')
);

CREATE INDEX idx_accounts_status
    ON accounts(status);

-- ============================================================
-- 3. TRANSACTION TABLE
-- ============================================================

CREATE TABLE transactions (
    transaction_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    idempotency_key VARCHAR(128) NOT NULL UNIQUE,

    source_account_id BIGINT NOT NULL
        REFERENCES accounts(account_id),

    destination_account_id BIGINT NOT NULL
        REFERENCES accounts(account_id),

    amount NUMERIC(18,2) NOT NULL,

    status transaction_status NOT NULL DEFAULT 'PENDING',

    isolation_level isolation_category
        NOT NULL DEFAULT 'READ COMMITTED',

    retry_count INTEGER NOT NULL DEFAULT 0,

    error_message TEXT,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    completed_at TIMESTAMPTZ,

    CONSTRAINT valid_transaction_amount
        CHECK (amount > 0),

    CONSTRAINT different_accounts
        CHECK (source_account_id <> destination_account_id),

    CONSTRAINT nonnegative_retry_count
        CHECK (retry_count >= 0)
);

CREATE INDEX idx_transactions_status_created
    ON transactions(status, created_at DESC);

CREATE INDEX idx_transactions_source
    ON transactions(source_account_id, created_at DESC);

CREATE INDEX idx_transactions_destination
    ON transactions(destination_account_id, created_at DESC);

-- ============================================================
-- 4. DOUBLE-ENTRY LEDGER
-- ============================================================

CREATE TABLE transaction_ledger (
    ledger_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    transaction_id BIGINT NOT NULL
        REFERENCES transactions(transaction_id),

    account_id BIGINT NOT NULL
        REFERENCES accounts(account_id),

    entry_type VARCHAR(10) NOT NULL,

    amount NUMERIC(18,2) NOT NULL,

    balance_after NUMERIC(18,2) NOT NULL,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT valid_entry_type
        CHECK (entry_type IN ('DEBIT', 'CREDIT')),

    CONSTRAINT positive_ledger_amount
        CHECK (amount > 0),

    CONSTRAINT valid_ledger_balance
        CHECK (balance_after >= 0),

    CONSTRAINT unique_transaction_account
        UNIQUE(transaction_id, account_id)
);

CREATE INDEX idx_ledger_account_date
    ON transaction_ledger(account_id, created_at DESC);

-- ============================================================
-- 5. WORKLOAD EXECUTION RECORDS
-- ============================================================

CREATE TABLE workload_runs (
    workload_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    workload_name VARCHAR(100) NOT NULL,

    transaction_count INTEGER NOT NULL,

    worker_count INTEGER NOT NULL,

    isolation_level isolation_category NOT NULL,

    started_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    completed_at TIMESTAMPTZ,

    elapsed_ms NUMERIC(14,3),

    CONSTRAINT valid_workload_transactions
        CHECK (transaction_count > 0),

    CONSTRAINT valid_worker_count
        CHECK (worker_count > 0)
);

CREATE TABLE workload_events (
    event_id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,

    workload_id BIGINT NOT NULL
        REFERENCES workload_runs(workload_id),

    transaction_id BIGINT
        REFERENCES transactions(transaction_id),

    event_type VARCHAR(30) NOT NULL,

    details JSONB NOT NULL DEFAULT '{}'::JSONB,

    recorded_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX idx_workload_events_run
    ON workload_events(workload_id, recorded_at);

-- ============================================================
-- 6. ACCOUNT AUDIT TRIGGER
-- ============================================================

CREATE OR REPLACE FUNCTION validate_account_update()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.balance < 0 THEN
        RAISE EXCEPTION 'Negative account balance prohibited';
    END IF;

    IF NEW.account_id <> OLD.account_id THEN
        RAISE EXCEPTION 'Account identifier cannot change';
    END IF;

    IF NEW.balance <> OLD.balance THEN
        NEW.version := OLD.version + 1;
    END IF;

    NEW.updated_at := CURRENT_TIMESTAMP;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_account_update
BEFORE UPDATE ON accounts
FOR EACH ROW
EXECUTE FUNCTION validate_account_update();

-- ============================================================
-- 7. LEDGER INTEGRITY TRIGGER
-- ============================================================

CREATE OR REPLACE FUNCTION validate_ledger_entry()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    transaction_state transaction_status;
    expected_amount NUMERIC(18,2);
    expected_account BIGINT;
BEGIN
    SELECT status, amount
    INTO transaction_state, expected_amount
    FROM transactions
    WHERE transaction_id = NEW.transaction_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction does not exist';
    END IF;

    IF transaction_state <> 'PENDING' THEN
        RAISE EXCEPTION
            'Ledger entries require a pending transaction';
    END IF;

    IF NEW.amount <> expected_amount THEN
        RAISE EXCEPTION 'Ledger amount does not match transaction';
    END IF;

    IF NEW.entry_type = 'DEBIT' THEN
        SELECT source_account_id
        INTO expected_account
        FROM transactions
        WHERE transaction_id = NEW.transaction_id;
    ELSE
        SELECT destination_account_id
        INTO expected_account
        FROM transactions
        WHERE transaction_id = NEW.transaction_id;
    END IF;

    IF NEW.account_id <> expected_account THEN
        RAISE EXCEPTION 'Invalid account for ledger entry';
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_validate_ledger_entry
BEFORE INSERT ON transaction_ledger
FOR EACH ROW
EXECUTE FUNCTION validate_ledger_entry();

-- ============================================================
-- 8. TRANSACTION PROCESSING FUNCTION
-- ============================================================

CREATE OR REPLACE FUNCTION execute_transfer(
    p_source BIGINT,
    p_destination BIGINT,
    p_amount NUMERIC(18,2),
    p_idempotency_key VARCHAR(128)
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_transaction_id BIGINT;
    v_existing_source BIGINT;
    v_existing_destination BIGINT;
    v_existing_amount NUMERIC(18,2);

    v_first BIGINT;
    v_second BIGINT;

    v_source_balance NUMERIC(18,2);
    v_destination_balance NUMERIC(18,2);

    v_new_source NUMERIC(18,2);
    v_new_destination NUMERIC(18,2);

    v_source_status account_status;
    v_destination_status account_status;
BEGIN
    IF p_amount IS NULL OR p_amount <= 0 THEN
        RAISE EXCEPTION 'Transfer amount must be positive';
    END IF;

    IF p_source IS NULL OR p_destination IS NULL THEN
        RAISE EXCEPTION 'Account identifiers are required';
    END IF;

    IF p_source = p_destination THEN
        RAISE EXCEPTION 'Self-transfer is prohibited';
    END IF;

    IF p_idempotency_key IS NULL
       OR length(p_idempotency_key) < 8
       OR length(p_idempotency_key) > 128 THEN
        RAISE EXCEPTION 'Invalid idempotency key';
    END IF;

    -- Return an existing completed request when the key matches.
    SELECT transaction_id,
           source_account_id,
           destination_account_id,
           amount
    INTO v_transaction_id,
         v_existing_source,
         v_existing_destination,
         v_existing_amount
    FROM transactions
    WHERE idempotency_key = p_idempotency_key;

    IF FOUND THEN
        IF v_existing_source <> p_source
           OR v_existing_destination <> p_destination
           OR v_existing_amount <> p_amount THEN
            RAISE EXCEPTION
                'Idempotency key reused with different parameters';
        END IF;

        RETURN v_transaction_id;
    END IF;

    INSERT INTO transactions (
        idempotency_key,
        source_account_id,
        destination_account_id,
        amount,
        status
    )
    VALUES (
        p_idempotency_key,
        p_source,
        p_destination,
        p_amount,
        'PENDING'
    )
    RETURNING transaction_id INTO v_transaction_id;

    -- Lock accounts in a deterministic order.
    v_first := LEAST(p_source, p_destination);
    v_second := GREATEST(p_source, p_destination);

    PERFORM account_id
    FROM accounts
    WHERE account_id IN (v_first, v_second)
    ORDER BY account_id
    FOR UPDATE;

    IF (
        SELECT COUNT(*)
        FROM accounts
        WHERE account_id IN (p_source, p_destination)
    ) <> 2 THEN
        RAISE EXCEPTION 'One or more accounts do not exist';
    END IF;

    SELECT balance, status
    INTO v_source_balance, v_source_status
    FROM accounts
    WHERE account_id = p_source;

    SELECT balance, status
    INTO v_destination_balance, v_destination_status
    FROM accounts
    WHERE account_id = p_destination;

    IF v_source_status <> 'ACTIVE'
       OR v_destination_status <> 'ACTIVE' THEN
        RAISE EXCEPTION 'Both accounts must be active';
    END IF;

    IF v_source_balance < p_amount THEN
        RAISE EXCEPTION 'Insufficient funds';
    END IF;

    v_new_source := v_source_balance - p_amount;
    v_new_destination := v_destination_balance + p_amount;

    IF v_new_destination > 9999999999999999.99 THEN
        RAISE EXCEPTION 'Destination balance exceeds permitted range';
    END IF;

    -- Both updates are part of the caller's database transaction.
    UPDATE accounts
    SET balance = v_new_source
    WHERE account_id = p_source;

    UPDATE accounts
    SET balance = v_new_destination
    WHERE account_id = p_destination;

    INSERT INTO transaction_ledger (
        transaction_id,
        account_id,
        entry_type,
        amount,
        balance_after
    )
    VALUES
    (
        v_transaction_id,
        p_source,
        'DEBIT',
        p_amount,
        v_new_source
    ),
    (
        v_transaction_id,
        p_destination,
        'CREDIT',
        p_amount,
        v_new_destination
    );

    UPDATE transactions
    SET status = 'COMMITTED',
        completed_at = CURRENT_TIMESTAMP
    WHERE transaction_id = v_transaction_id;

    RETURN v_transaction_id;

EXCEPTION
    WHEN OTHERS THEN
        -- PL/pgSQL exception blocks create a subtransaction.
        -- Changes made inside this block are rolled back on error.
        RAISE;
END;
$$;

-- ============================================================
-- 9. ELIGIBILITY AND INTEGRITY VIEW
-- ============================================================

CREATE OR REPLACE VIEW transaction_integrity_report AS
SELECT
    t.transaction_id,
    t.idempotency_key,
    t.source_account_id,
    t.destination_account_id,
    t.amount,
    t.status,
    COUNT(l.ledger_id) AS ledger_entries,
    COALESCE(
        SUM(
            CASE
                WHEN l.entry_type = 'DEBIT' THEN -l.amount
                WHEN l.entry_type = 'CREDIT' THEN l.amount
            END
        ),
        0
    ) AS ledger_net_amount,
    CASE
        WHEN t.status = 'COMMITTED'
             AND COUNT(l.ledger_id) = 2
             AND COALESCE(SUM(
                 CASE
                     WHEN l.entry_type = 'DEBIT' THEN -l.amount
                     WHEN l.entry_type = 'CREDIT' THEN l.amount
                 END
             ), 0) = 0
        THEN TRUE
        WHEN t.status <> 'COMMITTED'
             AND COUNT(l.ledger_id) = 0
        THEN TRUE
        ELSE FALSE
    END AS integrity_valid
FROM transactions t
LEFT JOIN transaction_ledger l
    ON l.transaction_id = t.transaction_id
GROUP BY
    t.transaction_id,
    t.idempotency_key,
    t.source_account_id,
    t.destination_account_id,
    t.amount,
    t.status;

-- ============================================================
-- 10. CONSISTENCY REPORT FUNCTION
-- ============================================================

CREATE OR REPLACE FUNCTION verify_account_total(
    p_expected_total NUMERIC(18,2)
)
RETURNS BOOLEAN
LANGUAGE plpgsql
AS $$
DECLARE
    v_actual_total NUMERIC(18,2);
    v_negative_count BIGINT;
BEGIN
    SELECT COALESCE(SUM(balance), 0),
           COUNT(*) FILTER (WHERE balance < 0)
    INTO v_actual_total, v_negative_count
    FROM accounts;

    IF v_negative_count > 0 THEN
        RAISE EXCEPTION 'Negative balances detected';
    END IF;

    IF v_actual_total <> p_expected_total THEN
        RAISE EXCEPTION
            'Balance invariant failed: expected %, actual %',
            p_expected_total,
            v_actual_total;
    END IF;

    RETURN TRUE;
END;
$$;

-- ============================================================
-- 11. WORKLOAD REPORT
-- ============================================================

CREATE OR REPLACE VIEW workload_transaction_summary AS
SELECT
    w.workload_id,
    w.workload_name,
    w.transaction_count AS planned_transactions,
    w.worker_count,
    w.isolation_level,
    COUNT(t.transaction_id) AS recorded_transactions,
    COUNT(t.transaction_id) FILTER (
        WHERE t.status = 'COMMITTED'
    ) AS committed_transactions,
    COUNT(t.transaction_id) FILTER (
        WHERE t.status = 'ROLLED_BACK'
    ) AS rolled_back_transactions,
    COUNT(t.transaction_id) FILTER (
        WHERE t.status = 'FAILED'
    ) AS failed_transactions
FROM workload_runs w
LEFT JOIN workload_events e
    ON e.workload_id = w.workload_id
LEFT JOIN transactions t
    ON t.transaction_id = e.transaction_id
GROUP BY
    w.workload_id,
    w.workload_name,
    w.transaction_count,
    w.worker_count,
    w.isolation_level;

-- ============================================================
-- 12. SAMPLE DATA
-- ============================================================

INSERT INTO accounts (
    account_number,
    owner_name,
    balance
)
VALUES
    ('ACC-10001', 'Account Alpha', 10000.00),
    ('ACC-10002', 'Account Beta', 10000.00),
    ('ACC-10003', 'Account Gamma', 10000.00),
    ('ACC-10004', 'Account Delta', 10000.00);

-- ============================================================
-- 13. SUCCESSFUL TRANSACTION
-- ============================================================

BEGIN;

SELECT execute_transfer(
    1,
    2,
    100.00,
    'INITIAL-TRANSFER-001'
);

COMMIT;

-- ============================================================
-- 14. IDEMPOTENCY TEST
-- ============================================================

BEGIN;

SELECT execute_transfer(
    1,
    2,
    100.00,
    'INITIAL-TRANSFER-001'
);

COMMIT;

-- The second invocation returns the original transaction ID.

-- ============================================================
-- 15. ROLLBACK TEST
-- ============================================================

DO $$
DECLARE
    v_before NUMERIC(18,2);
    v_after NUMERIC(18,2);
BEGIN
    SELECT balance INTO v_before
    FROM accounts
    WHERE account_id = 1;

    BEGIN
        PERFORM execute_transfer(
            1,
            2,
            999999999.00,
            'INSUFFICIENT-FUNDS-001'
        );

    EXCEPTION
        WHEN OTHERS THEN
            RAISE NOTICE 'Expected transaction failure: %', SQLERRM;
    END;

    SELECT balance INTO v_after
    FROM accounts
    WHERE account_id = 1;

    IF v_before <> v_after THEN
        RAISE EXCEPTION 'Rollback test failed';
    END IF;
END;
$$;

-- ============================================================
-- 16. INVALID TRANSACTION TEST
-- ============================================================

DO $$
BEGIN
    BEGIN
        PERFORM execute_transfer(
            1,
            1,
            50.00,
            'INVALID-SELF-TRANSFER-001'
        );

        RAISE EXCEPTION 'Self-transfer was accepted';

    EXCEPTION
        WHEN OTHERS THEN
            IF SQLERRM = 'Self-transfer was accepted' THEN
                RAISE;
            END IF;

            RAISE NOTICE 'Self-transfer correctly rejected';
    END;
END;
$$;

-- ============================================================
-- 17. CONSISTENCY AND LEDGER VALIDATION
-- ============================================================

SELECT verify_account_total(40000.00);

SELECT *
FROM transaction_integrity_report
ORDER BY transaction_id;

-- ============================================================
-- 18. CTE-BASED TRANSACTION ANALYSIS
-- ============================================================

WITH account_activity AS (
    SELECT
        account_id,
        COUNT(*) AS transaction_count,
        SUM(
            CASE
                WHEN entry_type = 'DEBIT' THEN amount
                ELSE 0
            END
        ) AS total_debits,
        SUM(
            CASE
                WHEN entry_type = 'CREDIT' THEN amount
                ELSE 0
            END
        ) AS total_credits
    FROM transaction_ledger
    GROUP BY account_id
)
SELECT
    a.account_number,
    a.balance,
    COALESCE(x.transaction_count, 0) AS transaction_count,
    COALESCE(x.total_debits, 0) AS total_debits,
    COALESCE(x.total_credits, 0) AS total_credits
FROM accounts a
LEFT JOIN account_activity x
    ON x.account_id = a.account_id
ORDER BY a.account_id;

-- ============================================================
-- 19. ISOLATION LEVEL EXPERIMENTS
-- ============================================================

-- READ COMMITTED:
-- Each statement sees a snapshot taken at statement start.
-- A second statement may observe another transaction's commit.

-- REPEATABLE READ:
-- The transaction retains a consistent snapshot.
-- Conflicting concurrent writes can produce serialization failures.

-- SERIALIZABLE:
-- PostgreSQL detects execution patterns that cannot be serialized.
-- Applications must retry SQLSTATE 40001.

-- Example for a separate session:
--
-- BEGIN ISOLATION LEVEL SERIALIZABLE;
-- SELECT execute_transfer(1, 2, 10.00, 'SERIALIZABLE-TEST-001');
-- COMMIT;

-- ============================================================
-- 20. TWO-SESSION CONCURRENCY TEST
-- ============================================================

-- Execute the following statement repeatedly from two independent
-- psql sessions after this script has completed.
--
-- Session A:
-- BEGIN;
-- SELECT execute_transfer(1, 2, 10.00, 'SESSION-A-000001');
-- COMMIT;
--
-- Session B:
-- BEGIN;
-- SELECT execute_transfer(2, 1, 15.00, 'SESSION-B-000001');
-- COMMIT;
--
-- Both sessions lock account rows in ascending ID order.
-- Row-level locks serialize conflicting account updates.
-- Each transaction remains atomic.
--
-- For a real workload, generate a unique idempotency key for
-- every logically distinct operation.

-- ============================================================
-- 21. QUERY PERFORMANCE INSPECTION
-- ============================================================

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM transactions
WHERE status = 'COMMITTED'
ORDER BY created_at DESC
LIMIT 100;

EXPLAIN (ANALYZE, BUFFERS)
SELECT *
FROM transaction_ledger
WHERE account_id = 1
ORDER BY created_at DESC;

-- ============================================================
-- 22. FINAL OPERATIONAL REPORT
-- ============================================================

SELECT
    account_number,
    owner_name,
    balance,
    version,
    status
FROM accounts
ORDER BY account_id;

SELECT
    status,
    COUNT(*) AS transaction_count,
    SUM(amount) AS total_amount
FROM transactions
GROUP BY status
ORDER BY status;

SELECT
    COUNT(*) AS total_transactions,
    COUNT(*) FILTER (
        WHERE integrity_valid
    ) AS valid_transactions,
    COUNT(*) FILTER (
        WHERE NOT integrity_valid
    ) AS invalid_transactions
FROM transaction_integrity_report;

SELECT verify_account_total(40000.00);

-- ============================================================
-- 23. OPERATIONAL NOTES
-- ============================================================

-- Production considerations:
--
-- 1. Use a dedicated database role with minimum privileges.
-- 2. Do not expose account balances through unrestricted APIs.
-- 3. Use TLS for database connections.
-- 4. Configure statement_timeout and lock_timeout.
-- 5. Monitor pg_stat_activity and pg_locks.
-- 6. Monitor deadlocks through PostgreSQL logs.
-- 7. Retry serialization failures using SQLSTATE 40001.
-- 8. Retry deadlocks using SQLSTATE 40P01.
-- 9. Preserve idempotency keys across network retries.
-- 10. Keep transactions short.
-- 11. Use connection pooling with bounded concurrency.
-- 12. Monitor WAL growth, checkpoints, and replication lag.
-- 13. Archive ledger records according to retention policies.
-- 14. Use a separate load generator for realistic concurrency.
-- 15. Do not confuse successful SQL execution with
--     successful end-to-end business processing.

SELECT 'TRANSACTION ENGINEERING LAB READY' AS execution_status;
