"use strict";

const { randomUUID } = require("node:crypto");
const { EventEmitter } = require("node:events");
const { setTimeout: delay } = require("node:timers/promises");

class PoolError extends Error {}
class PoolClosedError extends PoolError {}
class PoolTimeoutError extends PoolError {}
class InvalidConnectionError extends PoolError {}

const ConnectionState = Object.freeze({
    IDLE: "IDLE",
    ACTIVE: "ACTIVE",
    CLOSED: "CLOSED"
});

class Connection {
    constructor() {
        this.id = randomUUID();
        this.createdAt = Date.now();
        this.lastUsedAt = Date.now();
        this.state = ConnectionState.IDLE;
        this.healthy = true;
        this.usageCount = 0;
    }

    execute(operation) {
        if (this.state !== ConnectionState.ACTIVE) {
            throw new InvalidConnectionError(
                "Connection is not active"
            );
        }

        if (!this.healthy) {
            throw new InvalidConnectionError(
                "Connection failed health validation"
            );
        }

        if (typeof operation !== "function") {
            throw new TypeError(
                "Operation must be a function"
            );
        }

        this.usageCount++;
        this.lastUsedAt = Date.now();

        return operation({
            connectionId: this.id,
            usageCount: this.usageCount
        });
    }

    close() {
        this.state = ConnectionState.CLOSED;
        this.healthy = false;
    }
}

class ConnectionPool extends EventEmitter {
    constructor({
        minSize = 2,
        maxSize = 10,
        acquireTimeout = 2000,
        idleTimeout = 60000,
        maxLifetime = 300000,
        maxWaiters = 100
    } = {}) {
        super();

        if (
            !Number.isInteger(minSize) ||
            !Number.isInteger(maxSize) ||
            minSize < 0 ||
            maxSize < 1 ||
            minSize > maxSize
        ) {
            throw new RangeError("Invalid pool size");
        }

        if (
            acquireTimeout <= 0 ||
            idleTimeout <= 0 ||
            maxLifetime <= 0 ||
            maxWaiters < 0
        ) {
            throw new RangeError("Invalid pool configuration");
        }

        this.config = {
            minSize,
            maxSize,
            acquireTimeout,
            idleTimeout,
            maxLifetime,
            maxWaiters
        };

        this.idle = [];
        this.active = new Map();
        this.waiters = [];
        this.total = 0;
        this.closed = false;

        this.metrics = {
            created: 0,
            destroyed: 0,
            acquired: 0,
            failed: 0,
            peakActive: 0,
            totalWaitMs: 0
        };

        for (let i = 0; i < minSize; i++) {
            this.idle.push(this.createConnection());
        }
    }

    createConnection() {
        if (this.total >= this.config.maxSize) {
            throw new PoolError("Maximum pool size reached");
        }

        const connection = new Connection();
        this.total++;
        this.metrics.created++;

        this.emit("connectionCreated", {
            connectionId: connection.id
        });

        return connection;
    }

    isExpired(connection) {
        const now = Date.now();

        return (
            now - connection.createdAt > this.config.maxLifetime ||
            now - connection.lastUsedAt > this.config.idleTimeout
        );
    }

    destroy(connection) {
        if (connection.state === ConnectionState.CLOSED) {
            return;
        }

        connection.close();
        this.total--;
        this.metrics.destroyed++;

        this.emit("connectionDestroyed", {
            connectionId: connection.id
        });
    }

    replenish() {
        while (
            this.total < this.config.minSize &&
            this.total < this.config.maxSize
        ) {
            this.idle.push(this.createConnection());
        }
    }

    takeIdle() {
        while (this.idle.length > 0) {
            const connection = this.idle.shift();

            if (
                this.isExpired(connection) ||
                !connection.healthy
            ) {
                this.destroy(connection);
                continue;
            }

            return connection;
        }

        return null;
    }

    activate(connection) {
        connection.state = ConnectionState.ACTIVE;
        connection.lastUsedAt = Date.now();

        this.active.set(connection.id, connection);

        this.metrics.acquired++;
        this.metrics.peakActive = Math.max(
            this.metrics.peakActive,
            this.active.size
        );

        this.emit("acquired", {
            connectionId: connection.id,
            active: this.active.size
        });

        return connection;
    }

    acquire() {
        if (this.closed) {
            return Promise.reject(
                new PoolClosedError("Pool is closed")
            );
        }

        const connection = this.takeIdle();

        if (connection) {
            return Promise.resolve(this.activate(connection));
        }

        if (this.total < this.config.maxSize) {
            return Promise.resolve(
                this.activate(this.createConnection())
            );
        }

        if (this.waiters.length >= this.config.maxWaiters) {
            this.metrics.failed++;
            return Promise.reject(
                new PoolTimeoutError("Waiter queue is full")
            );
        }

        return new Promise((resolve, reject) => {
            const waiter = {
                resolve,
                reject,
                startedAt: Date.now(),
                timer: null,
                settled: false
            };

            waiter.timer = setTimeout(() => {
                if (waiter.settled) return;

                waiter.settled = true;

                const index = this.waiters.indexOf(waiter);

                if (index !== -1) {
                    this.waiters.splice(index, 1);
                }

                this.metrics.failed++;

                reject(
                    new PoolTimeoutError(
                        "Connection acquisition timed out"
                    )
                );
            }, this.config.acquireTimeout);

            this.waiters.push(waiter);
        });
    }

    release(connection) {
        if (
            !connection ||
            this.active.get(connection.id) !== connection
        ) {
            throw new InvalidConnectionError(
                "Connection is not owned by this pool"
            );
        }

        this.active.delete(connection.id);

        if (
            this.closed ||
            !connection.healthy ||
            this.isExpired(connection)
        ) {
            this.destroy(connection);
        } else {
            connection.state = ConnectionState.IDLE;
            connection.lastUsedAt = Date.now();
            this.idle.push(connection);
        }

        this.emit("released", {
            connectionId: connection.id,
            active: this.active.size
        });

        this.replenish();
        this.dispatch();
    }

    dispatch() {
        while (this.waiters.length > 0) {
            const waiter = this.waiters[0];

            if (waiter.settled) {
                this.waiters.shift();
                continue;
            }

            const connection = this.takeIdle();

            if (!connection) {
                if (this.total < this.config.maxSize) {
                    this.idle.push(this.createConnection());
                    continue;
                }

                break;
            }

            this.waiters.shift();

            waiter.settled = true;
            clearTimeout(waiter.timer);

            this.metrics.totalWaitMs +=
                Date.now() - waiter.startedAt;

            waiter.resolve(this.activate(connection));
        }
    }

    async withConnection(operation) {
        const connection = await this.acquire();

        try {
            return await connection.execute(operation);
        } finally {
            this.release(connection);
        }
    }

    invalidate(connectionId) {
        const active = this.active.get(connectionId);

        if (active) {
            active.healthy = false;
            return;
        }

        const idle = this.idle.find(
            connection => connection.id === connectionId
        );

        if (idle) {
            idle.healthy = false;
            return;
        }

        throw new InvalidConnectionError(
            "Connection not found"
        );
    }

    maintenance() {
        if (this.closed) return;

        const retained = [];

        for (const connection of this.idle) {
            if (
                this.isExpired(connection) ||
                !connection.healthy
            ) {
                this.destroy(connection);
            } else {
                retained.push(connection);
            }
        }

        this.idle = retained;
        this.replenish();
        this.dispatch();
    }

    statistics() {
        return {
            total: this.total,
            idle: this.idle.length,
            active: this.active.size,
            waiting: this.waiters.length,
            maxSize: this.config.maxSize,
            metrics: { ...this.metrics },
            averageWaitMs: this.metrics.acquired
                ? this.metrics.totalWaitMs /
                  this.metrics.acquired
                : 0
        };
    }

    close() {
        if (this.closed) return;

        this.closed = true;

        for (const waiter of this.waiters) {
            if (waiter.settled) continue;

            waiter.settled = true;
            clearTimeout(waiter.timer);

            waiter.reject(
                new PoolClosedError("Pool closed while waiting")
            );
        }

        this.waiters = [];

        for (const connection of this.idle) {
            this.destroy(connection);
        }

        this.idle = [];

        for (const connection of this.active.values()) {
            connection.healthy = false;
        }

        this.emit("closed");
    }
}

class DatabaseConnectionManager {
    constructor() {
        this.pools = new Map();
    }

    register(name, configuration) {
        if (!name || this.pools.has(name)) {
            throw new Error("Invalid or duplicate pool name");
        }

        this.pools.set(
            name,
            new ConnectionPool(configuration)
        );
    }

    get(name) {
        const pool = this.pools.get(name);

        if (!pool) {
            throw new Error(`Unknown pool: ${name}`);
        }

        return pool;
    }

    closeAll() {
        for (const pool of this.pools.values()) {
            pool.close();
        }
    }
}

async function runTests() {
    const pool = new ConnectionPool({
        minSize: 1,
        maxSize: 2,
        acquireTimeout: 150,
        maxWaiters: 2
    });

    const first = await pool.acquire();
    const second = await pool.acquire();

    let timedOut = false;

    try {
        await pool.acquire();
    } catch (error) {
        timedOut = error instanceof PoolTimeoutError;
    }

    if (!timedOut) {
        throw new Error("Pool timeout test failed");
    }

    pool.release(first);
    pool.release(second);

    const result = await pool.withConnection(
        context => ({
            status: "success",
            connection: context.connectionId
        })
    );

    if (result.status !== "success") {
        throw new Error("Execution test failed");
    }

    const connection = await pool.acquire();
    pool.invalidate(connection.id);
    pool.release(connection);

    if (pool.statistics().active !== 0) {
        throw new Error("Active connection leak");
    }

    pool.close();

    try {
        await pool.acquire();
        throw new Error("Closed pool test failed");
    } catch (error) {
        if (!(error instanceof PoolClosedError)) {
            throw error;
        }
    }

    console.log("All JavaScript tests passed.");
}

async function main() {
    const manager = new DatabaseConnectionManager();

    manager.register("primary", {
        minSize: 2,
        maxSize: 5,
        acquireTimeout: 1000,
        idleTimeout: 60000,
        maxLifetime: 300000
    });

    const pool = manager.get("primary");

    pool.on("connectionCreated", event => {
        console.log("Created:", event.connectionId);
    });

    pool.on("acquired", event => {
        console.log("Active connections:", event.active);
    });

    try {
        const operations = Array.from(
            { length: 12 },
            (_, index) =>
                pool.withConnection(async context => {
                    await delay(30);

                    return {
                        task: index,
                        connectionId: context.connectionId
                    };
                })
        );

        const results = await Promise.allSettled(operations);

        console.log(
            "Completed:",
            results.filter(r => r.status === "fulfilled").length
        );

        console.log(
            "Rejected:",
            results.filter(r => r.status === "rejected").length
        );

        pool.maintenance();

        console.log("Statistics:", pool.statistics());

        await runTests();

    } finally {
        manager.closeAll();
    }
}

main().catch(error => {
    console.error("Application failure:", error);
    process.exitCode = 1;
});
