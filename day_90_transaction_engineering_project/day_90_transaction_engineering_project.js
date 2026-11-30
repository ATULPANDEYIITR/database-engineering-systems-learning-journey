'use strict';

/*
 * Transaction Engineering Project
 * Concurrent transaction workload simulator.
 *
 * Features:
 * - Asynchronous transaction execution
 * - Promise-based workload scheduling
 * - Account-level mutexes
 * - Deadlock-safe lock acquisition
 * - Atomic balance updates
 * - Optimistic version checks
 * - Retry policies
 * - Idempotency keys
 * - Transaction event logging
 * - Workload metrics and invariant testing
 *
 * Runtime: Node.js 18+
 * Dependencies: None
 */

const { randomUUID } = require('node:crypto');
const { performance } = require('node:perf_hooks');
const { EventEmitter } = require('node:events');

const Status = Object.freeze({
    PENDING: 'PENDING',
    COMMITTED: 'COMMITTED',
    ROLLED_BACK: 'ROLLED_BACK',
    FAILED: 'FAILED'
});

class TransactionError extends Error {}

class InsufficientFundsError extends TransactionError {}

class AccountNotFoundError extends TransactionError {}

class ValidationError extends TransactionError {}

function validateAmount(amount) {
    if (!Number.isSafeInteger(amount) || amount <= 0) {
        throw new ValidationError(
            'Amount must be a positive integer in minor currency units'
        );
    }
}

class Mutex {
    constructor() {
        this.locked = false;
        this.waiters = [];
    }

    acquire() {
        return new Promise(resolve => {
            const grant = () => {
                this.locked = true;
                let released = false;

                resolve(() => {
                    if (released) {
                        throw new Error('Mutex released twice');
                    }

                    released = true;

                    const next = this.waiters.shift();

                    if (next) {
                        next();
                    } else {
                        this.locked = false;
                    }
                });
            };

            if (!this.locked) {
                grant();
            } else {
                this.waiters.push(grant);
            }
        });
    }
}

class Account {
    constructor(id, balance) {
        if (!id || !Number.isSafeInteger(balance) || balance < 0) {
            throw new ValidationError('Invalid account definition');
        }

        this.id = id;
        this.balance = balance;
        this.version = 0;
        this.mutex = new Mutex();
    }
}

class TransactionEngine extends EventEmitter {
    constructor(accounts) {
        super();

        if (!Array.isArray(accounts) || accounts.length === 0) {
            throw new ValidationError('Accounts are required');
        }

        this.accounts = new Map();

        for (const account of accounts) {
            if (this.accounts.has(account.id)) {
                throw new ValidationError('Duplicate account ID');
            }

            this.accounts.set(account.id, account);
        }

        this.records = [];
        this.idempotency = new Map();
    }

    getAccount(id) {
        const account = this.accounts.get(id);

        if (!account) {
            throw new AccountNotFoundError(`Unknown account: ${id}`);
        }

        return account;
    }

    async withLocks(accounts, callback) {
        const ordered = [...accounts].sort(
            (a, b) => a.id.localeCompare(b.id)
        );

        const releases = [];

        try {
            for (const account of ordered) {
                releases.push(await account.mutex.acquire());
            }

            return await callback();
        } finally {
            for (const release of releases.reverse()) {
                release();
            }
        }
    }

    async transfer({
        sourceId,
        destinationId,
        amount,
        idempotencyKey,
        maxRetries = 3
    }) {
        validateAmount(amount);

        if (sourceId === destinationId) {
            throw new ValidationError('Self-transfer is prohibited');
        }

        if (!Number.isInteger(maxRetries) || maxRetries < 0) {
            throw new ValidationError('Invalid retry count');
        }

        if (
            typeof idempotencyKey !== 'string' ||
            idempotencyKey.length < 8 ||
            idempotencyKey.length > 128
        ) {
            throw new ValidationError('Valid idempotency key required');
        }

        const previous = this.idempotency.get(idempotencyKey);

        if (previous) {
            if (
                previous.sourceId !== sourceId ||
                previous.destinationId !== destinationId ||
                previous.amount !== amount
            ) {
                throw new ValidationError(
                    'Idempotency key reused with different parameters'
                );
            }

            return previous.promise;
        }

        const source = this.getAccount(sourceId);
        const destination = this.getAccount(destinationId);

        const record = {
            id: randomUUID(),
            sourceId,
            destinationId,
            amount,
            status: Status.PENDING,
            retries: 0,
            startedAt: performance.now(),
            completedAt: null,
            error: null
        };

        this.records.push(record);

        const operation = this.executeWithRetry(
            source,
            destination,
            record,
            maxRetries
        );

        this.idempotency.set(idempotencyKey, {
            sourceId,
            destinationId,
            amount,
            promise: operation
        });

        return operation;
    }

    async executeWithRetry(source, destination, record, maxRetries) {
        for (let attempt = 0; attempt <= maxRetries; attempt++) {
            record.retries = attempt;

            try {
                await this.withLocks(
                    [source, destination],
                    async () => {
                        const sourceVersion = source.version;
                        const destinationVersion = destination.version;

                        if (source.balance < record.amount) {
                            throw new InsufficientFundsError(
                                `Insufficient funds in ${source.id}`
                            );
                        }

                        const nextSource =
                            source.balance - record.amount;

                        const nextDestination =
                            destination.balance + record.amount;

                        if (
                            !Number.isSafeInteger(nextDestination) ||
                            !Number.isSafeInteger(nextSource)
                        ) {
                            throw new ValidationError(
                                'Balance exceeds safe integer range'
                            );
                        }

                        if (
                            source.version !== sourceVersion ||
                            destination.version !== destinationVersion
                        ) {
                            throw new TransactionError(
                                'Concurrent modification detected'
                            );
                        }

                        source.balance = nextSource;
                        destination.balance = nextDestination;

                        source.version++;
                        destination.version++;
                    }
                );

                record.status = Status.COMMITTED;

                this.emit('committed', {
                    transactionId: record.id,
                    sourceId: source.id,
                    destinationId: destination.id,
                    amount: record.amount
                });

                break;

            } catch (error) {
                if (
                    error instanceof InsufficientFundsError ||
                    error instanceof ValidationError
                ) {
                    record.status = Status.ROLLED_BACK;
                    record.error = error.message;
                    break;
                }

                if (attempt === maxRetries) {
                    record.status = Status.FAILED;
                    record.error = error.message;
                    break;
                }

                await new Promise(resolve =>
                    setTimeout(resolve, Math.min(2 ** attempt, 50))
                );
            }
        }

        record.completedAt = performance.now();
        record.durationMs = record.completedAt - record.startedAt;

        this.emit('completed', record);

        return Object.freeze({ ...record });
    }

    async snapshot() {
        const accounts = [...this.accounts.values()];

        return this.withLocks(accounts, async () => {
            return Object.fromEntries(
                accounts.map(account => [
                    account.id,
                    account.balance
                ])
            );
        });
    }

    async verifyInvariant(expectedTotal) {
        const balances = await this.snapshot();

        const actualTotal = Object.values(balances)
            .reduce((sum, value) => sum + BigInt(value), 0n);

        if (actualTotal !== BigInt(expectedTotal)) {
            throw new Error(
                `Invariant violated: expected ${expectedTotal}, ` +
                `found ${actualTotal}`
            );
        }

        if (Object.values(balances).some(balance => balance < 0)) {
            throw new Error('Negative account balance');
        }

        return true;
    }

    getMetrics() {
        const counts = Object.fromEntries(
            Object.values(Status).map(status => [
                status,
                this.records.filter(
                    record => record.status === status
                ).length
            ])
        );

        const durations = this.records.map(
            record => record.durationMs || 0
        );

        const averageLatency = durations.length
            ? durations.reduce((sum, value) => sum + value, 0)
                / durations.length
            : 0;

        return {
            total: this.records.length,
            counts,
            averageLatencyMs: averageLatency,
            maxLatencyMs: Math.max(0, ...durations)
        };
    }
}

async function runWorkload(engine, transactionCount, concurrency) {
    if (
        !Number.isInteger(transactionCount) ||
        transactionCount <= 0 ||
        !Number.isInteger(concurrency) ||
        concurrency <= 0
    ) {
        throw new ValidationError('Invalid workload configuration');
    }

    const ids = [...engine.accounts.keys()];

    if (ids.length < 2) {
        throw new ValidationError('At least two accounts required');
    }

    const initialTotal = ids.reduce(
        (sum, id) => sum + BigInt(engine.accounts.get(id).balance),
        0n
    );

    const tasks = Array.from(
        { length: transactionCount },
        (_, index) => {
            const sourceIndex = index % ids.length;
            const destinationIndex = (sourceIndex + 1) % ids.length;

            return {
                sourceId: ids[sourceIndex],
                destinationId: ids[destinationIndex],
                amount: (index % 100) + 1,
                idempotencyKey: `workload-key-${index}`
            };
        }
    );

    let nextTask = 0;

    const start = performance.now();

    async function worker() {
        while (true) {
            const index = nextTask++;

            if (index >= tasks.length) {
                return;
            }

            await engine.transfer(tasks[index]);
        }
    }

    await Promise.all(
        Array.from(
            { length: Math.min(concurrency, transactionCount) },
            () => worker()
        )
    );

    const elapsed = performance.now() - start;

    await engine.verifyInvariant(initialTotal);

    return {
        submitted: transactionCount,
        concurrency,
        elapsedMs: elapsed,
        throughput: transactionCount / (elapsed / 1000),
        metrics: engine.getMetrics()
    };
}

async function runTests() {
    const engine = new TransactionEngine([
        new Account('ACC-001', 100000),
        new Account('ACC-002', 100000),
        new Account('ACC-003', 100000),
        new Account('ACC-004', 100000)
    ]);

    engine.on('committed', event => {
        if (!event.transactionId) {
            throw new Error('Invalid transaction event');
        }
    });

    const initialTotal = 400000n;

    const successful = await engine.transfer({
        sourceId: 'ACC-001',
        destinationId: 'ACC-002',
        amount: 1000,
        idempotencyKey: 'initial-transfer-001'
    });

    if (successful.status !== Status.COMMITTED) {
        throw new Error('Transfer should commit');
    }

    // Repeated requests with the same key must not transfer twice.
    const repeated = await engine.transfer({
        sourceId: 'ACC-001',
        destinationId: 'ACC-002',
        amount: 1000,
        idempotencyKey: 'initial-transfer-001'
    });

    if (repeated.id !== successful.id) {
        throw new Error('Idempotency failure');
    }

    const beforeFailure = await engine.snapshot();

    const failed = await engine.transfer({
        sourceId: 'ACC-001',
        destinationId: 'ACC-002',
        amount: 99999999,
        idempotencyKey: 'insufficient-funds-001'
    });

    if (failed.status !== Status.ROLLED_BACK) {
        throw new Error('Insufficient funds were not rejected');
    }

    const afterFailure = await engine.snapshot();

    if (JSON.stringify(beforeFailure) !== JSON.stringify(afterFailure)) {
        throw new Error('Failed transaction modified balances');
    }

    const workload = await runWorkload(engine, 2000, 16);

    await engine.verifyInvariant(initialTotal);

    console.log('\nCONCURRENT TRANSACTION REPORT');
    console.log(JSON.stringify(workload, null, 2));

    console.log('\nFINAL ACCOUNT BALANCES');
    console.log(await engine.snapshot());

    console.log('\nALL TESTS PASSED');
}

runTests().catch(error => {
    console.error('WORKLOAD FAILURE:', error.message);
    process.exitCode = 1;
});
