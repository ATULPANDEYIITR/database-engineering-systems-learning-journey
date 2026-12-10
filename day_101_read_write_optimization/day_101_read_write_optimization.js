"use strict";

/*
 * Read/Write Optimization: Workload Separation and Read Replicas.
 *
 * Node.js 18+.
 *
 * Demonstrates:
 * - Asynchronous read/write workload routing.
 * - Primary-only writes.
 * - Replica selection using weighted load balancing.
 * - Consistency policies.
 * - Replication lag.
 * - Circuit-breaker behavior.
 * - Retry-safe writes.
 * - Read fallback.
 * - Event-driven monitoring.
 * - Concurrent request handling.
 *
 * No third-party dependencies.
 */

const { EventEmitter } = require("node:events");
const fs = require("node:fs/promises");

class DatabaseError extends Error {}
class ValidationError extends DatabaseError {}
class ReplicaUnavailableError extends DatabaseError {}
class VersionConflictError extends DatabaseError {}

const Consistency = Object.freeze({
    STRONG: "strong",
    BOUNDED: "bounded",
    EVENTUAL: "eventual",
    READ_YOUR_WRITES: "read_your_writes"
});

const NodeStatus = Object.freeze({
    HEALTHY: "healthy",
    DEGRADED: "degraded",
    OFFLINE: "offline"
});

function validateCustomer(customer) {
    if (
        typeof customer !== "string" ||
        customer.trim().length === 0 ||
        customer.trim().length > 100
    ) {
        throw new ValidationError("Invalid customer name.");
    }

    return customer.trim();
}

function validateAmount(amount) {
    if (
        typeof amount !== "number" ||
        !Number.isFinite(amount) ||
        amount <= 0 ||
        amount > 1_000_000_000
    ) {
        throw new ValidationError("Invalid transaction amount.");
    }
}

class DatabaseNode {
    constructor(name, role, weight = 1) {
        this.name = name;
        this.role = role;
        this.weight = weight;
        this.status = NodeStatus.HEALTHY;
        this.appliedVersion = 0;
        this.records = new Map();
        this.lastHeartbeat = Date.now();
        this.failures = 0;
        this.openUntil = 0;
    }

    isAvailable() {
        return (
            this.status === NodeStatus.HEALTHY &&
            Date.now() - this.lastHeartbeat < 60000 &&
            Date.now() >= this.openUntil
        );
    }

    recordFailure() {
        this.failures++;

        // Open the circuit after repeated failures.
        if (this.failures >= 3) {
            this.openUntil = Date.now() + 5000;
            this.failures = 0;
        }
    }

    recordSuccess() {
        this.failures = 0;
        this.lastHeartbeat = Date.now();
    }
}

class WorkloadMetrics {
    constructor() {
        this.reads = 0;
        this.writes = 0;
        this.primaryReads = 0;
        this.replicaReads = 0;
        this.fallbacks = 0;
        this.staleReads = 0;
        this.failures = 0;
        this.totalLatencyMs = 0;
        this.latencies = [];
    }

    recordLatency(duration) {
        this.totalLatencyMs += duration;
        this.latencies.push(duration);

        if (this.latencies.length > 10000) {
            this.latencies.shift();
        }
    }

    percentile(p) {
        if (this.latencies.length === 0) return 0;

        const sorted = [...this.latencies].sort((a, b) => a - b);
        const index = Math.min(
            sorted.length - 1,
            Math.ceil(p * sorted.length) - 1
        );

        return Number(sorted[index].toFixed(3));
    }

    report() {
        const totalReadRequests =
            this.primaryReads + this.replicaReads;

        return {
            reads: this.reads,
            writes: this.writes,
            primaryReads: this.primaryReads,
            replicaReads: this.replicaReads,
            replicaReadPercentage: totalReadRequests
                ? Number(
                    (
                        this.replicaReads /
                        totalReadRequests *
                        100
                    ).toFixed(2)
                )
                : 0,
            fallbacks: this.fallbacks,
            staleReads: this.staleReads,
            failures: this.failures,
            averageLatencyMs:
                this.reads + this.writes
                    ? Number(
                        (
                            this.totalLatencyMs /
                            (this.reads + this.writes)
                        ).toFixed(3)
                    )
                    : 0,
            p95LatencyMs: this.percentile(0.95)
        };
    }
}

class ReadWriteRouter extends EventEmitter {
    constructor() {
        super();

        this.primary = new DatabaseNode("primary-01", "primary");

        this.replicas = [
            new DatabaseNode("replica-01", "replica", 3),
            new DatabaseNode("replica-02", "replica", 2),
            new DatabaseNode("replica-03", "replica", 1)
        ];

        this.metrics = new WorkloadMetrics();
        this.idempotency = new Map();
        this.nextId = 1;
        this.version = 0;
        this.rotation = 0;
        this.writeQueue = Promise.resolve();
    }

    async write(customer, amount, idempotencyKey, expectedVersion = null) {
        const started = performance.now();

        customer = validateCustomer(customer);
        validateAmount(amount);

        if (
            typeof idempotencyKey !== "string" ||
            idempotencyKey.length === 0 ||
            idempotencyKey.length > 128
        ) {
            throw new ValidationError("Invalid idempotency key.");
        }

        // Serialize primary mutations to prevent lost updates.
        const operation = this.writeQueue.then(() => {
            const previous = this.idempotency.get(idempotencyKey);

            if (previous) {
                if (
                    previous.customer !== customer ||
                    previous.amount !== amount
                ) {
                    throw new ValidationError(
                        "Idempotency key reused with different data."
                    );
                }

                return previous;
            }

            if (!this.primary.isAvailable()) {
                throw new DatabaseError("Primary is unavailable.");
            }

            if (
                expectedVersion !== null &&
                expectedVersion !== this.version
            ) {
                throw new VersionConflictError(
                    "Expected version does not match primary."
                );
            }

            const record = Object.freeze({
                id: this.nextId++,
                customer,
                amount,
                version: ++this.version,
                createdAt: new Date().toISOString()
            });

            this.primary.records.set(record.id, record);
            this.primary.appliedVersion = this.version;
            this.idempotency.set(idempotencyKey, record);

            this.metrics.writes++;

            this.emit("writeCommitted", {
                recordId: record.id,
                version: record.version
            });

            return record;
        });

        // Keep the queue usable even if an earlier operation fails.
        this.writeQueue = operation.catch(() => undefined);

        try {
            const result = await operation;
            this.metrics.recordLatency(performance.now() - started);
            return result;
        } catch (error) {
            this.metrics.failures++;
            throw error;
        }
    }

    async replicate(name = null) {
        const selected = this.replicas.filter(
            node => name === null || node.name === name
        );

        if (selected.length === 0) {
            throw new ValidationError("Unknown replica.");
        }

        // Wait for committed writes before taking the snapshot.
        await this.writeQueue;

        let synchronized = 0;

        for (const replica of selected) {
            if (replica.status === NodeStatus.OFFLINE) continue;

            replica.records = new Map(this.primary.records);
            replica.appliedVersion = this.primary.appliedVersion;
            replica.recordSuccess();

            synchronized++;

            this.emit("replicaSynchronized", {
                node: replica.name,
                version: replica.appliedVersion
            });
        }

        return synchronized;
    }

    chooseReplica(minimumVersion = 0) {
        const eligible = this.replicas.filter(
            node =>
                node.isAvailable() &&
                node.appliedVersion >= minimumVersion
        );

        if (eligible.length === 0) return null;

        const totalWeight = eligible.reduce(
            (sum, node) => sum + node.weight,
            0
        );

        this.rotation = (this.rotation + 1) % totalWeight;

        let position = this.rotation;

        for (const node of eligible) {
            if (position < node.weight) return node;
            position -= node.weight;
        }

        return eligible[eligible.length - 1];
    }

    async read(id, options = {}) {
        const started = performance.now();

        const {
            consistency = Consistency.EVENTUAL,
            maxLagVersions = 0,
            lastWriteVersion = 0,
            allowPrimaryFallback = true
        } = options;

        if (!Number.isSafeInteger(id) || id <= 0) {
            throw new ValidationError("Invalid record ID.");
        }

        if (
            !Object.values(Consistency).includes(consistency) ||
            !Number.isInteger(maxLagVersions) ||
            maxLagVersions < 0 ||
            !Number.isInteger(lastWriteVersion) ||
            lastWriteVersion < 0
        ) {
            throw new ValidationError("Invalid read policy.");
        }

        try {
            const primaryVersion = this.primary.appliedVersion;

            let node = null;

            if (consistency === Consistency.STRONG) {
                node = this.primary;
            } else {
                let minimumVersion = 0;

                if (consistency === Consistency.BOUNDED) {
                    minimumVersion = Math.max(
                        0,
                        primaryVersion - maxLagVersions
                    );
                }

                if (consistency === Consistency.READ_YOUR_WRITES) {
                    minimumVersion = lastWriteVersion;
                }

                node = this.chooseReplica(minimumVersion);
            }

            if (!node) {
                if (!allowPrimaryFallback) {
                    throw new ReplicaUnavailableError(
                        "No eligible replica is available."
                    );
                }

                if (!this.primary.isAvailable()) {
                    throw new DatabaseError(
                        "Primary database is unavailable."
                    );
                }

                node = this.primary;
                this.metrics.fallbacks++;
            }

            if (!node.isAvailable()) {
                throw new DatabaseError(
                    `Database node ${node.name} is unavailable.`
                );
            }

            const record = node.records.get(id) ?? null;

            if (node.role === "primary") {
                this.metrics.primaryReads++;
            } else {
                this.metrics.replicaReads++;
            }

            if (
                record &&
                record.version < primaryVersion
            ) {
                this.metrics.staleReads++;
            }

            this.metrics.reads++;

            this.emit("readCompleted", {
                id,
                node: node.name,
                consistency,
                found: record !== null
            });

            return record;
        } catch (error) {
            this.metrics.failures++;
            throw error;
        } finally {
            this.metrics.recordLatency(performance.now() - started);
        }
    }

    setStatus(name, status) {
        if (!Object.values(NodeStatus).includes(status)) {
            throw new ValidationError("Invalid node status.");
        }

        const node = [
            this.primary,
            ...this.replicas
        ].find(item => item.name === name);

        if (!node) {
            throw new ValidationError("Unknown database node.");
        }

        node.status = status;

        if (status !== NodeStatus.OFFLINE) {
            node.lastHeartbeat = Date.now();
        }

        this.emit("nodeStatusChanged", { name, status });
    }

    healthReport() {
        return [this.primary, ...this.replicas].map(node => ({
            name: node.name,
            role: node.role,
            status: node.status,
            available: node.isAvailable(),
            version: node.appliedVersion,
            lagVersions:
                node.role === "replica"
                    ? this.version - node.appliedVersion
                    : 0
        }));
    }
}

async function runTests(router) {
    let eventCount = 0;

    router.on("writeCommitted", () => eventCount++);
    router.on("replicaSynchronized", () => eventCount++);

    const first = await router.write(
        "Northwind Ltd",
        12500,
        "order-001"
    );

    const retry = await router.write(
        "Northwind Ltd",
        12500,
        "order-001"
    );

    if (first.id !== retry.id) {
        throw new Error("Idempotency test failed.");
    }

    // Strong consistency reads from the primary.
    const strong = await router.read(first.id, {
        consistency: Consistency.STRONG
    });

    if (!strong || strong.id !== first.id) {
        throw new Error("Strong read failed.");
    }

    // Eventual read before replication returns no record.
    const beforeReplication = await router.read(first.id);

    if (beforeReplication !== null) {
        throw new Error("Unexpected replica data.");
    }

    await router.replicate();

    const eventual = await router.read(first.id);

    if (!eventual || eventual.id !== first.id) {
        throw new Error("Replica read failed.");
    }

    const bounded = await router.read(first.id, {
        consistency: Consistency.BOUNDED,
        maxLagVersions: 0
    });

    if (!bounded) {
        throw new Error("Bounded read failed.");
    }

    const readYourWrites = await router.read(first.id, {
        consistency: Consistency.READ_YOUR_WRITES,
        lastWriteVersion: first.version
    });

    if (!readYourWrites) {
        throw new Error("Read-your-writes test failed.");
    }

    await router.write("Contoso Ltd", 4500, "order-002");

    // Replica lag must be detected.
    try {
        await router.read(2, {
            consistency: Consistency.BOUNDED,
            maxLagVersions: 0,
            allowPrimaryFallback: false
        });
        throw new Error("Stale replica was incorrectly accepted.");
    } catch (error) {
        if (!(error instanceof ReplicaUnavailableError)) {
            throw error;
        }
    }

    await router.replicate("replica-02");

    const synchronizedRead = await router.read(2, {
        consistency: Consistency.BOUNDED,
        maxLagVersions: 0
    });

    if (!synchronizedRead) {
        throw new Error("Synchronized replica read failed.");
    }

    // Optimistic concurrency control.
    try {
        await router.write(
            "Conflict",
            200,
            "order-003",
            0
        );
        throw new Error("Version conflict was not detected.");
    } catch (error) {
        if (!(error instanceof VersionConflictError)) {
            throw error;
        }
    }

    // Replica failure should not prevent primary writes.
    router.setStatus("replica-01", NodeStatus.OFFLINE);

    const third = await router.write(
        "Fabrikam Ltd",
        900,
        "order-003"
    );

    if (!third) {
        throw new Error("Write failed after replica failure.");
    }

    // Invalid input.
    try {
        await router.write("", 100, "invalid");
        throw new Error("Invalid customer accepted.");
    } catch (error) {
        if (!(error instanceof ValidationError)) {
            throw error;
        }
    }

    if (eventCount < 2) {
        throw new Error("Event notifications were not emitted.");
    }

    console.log("All JavaScript tests passed.");
}

async function main() {
    const router = new ReadWriteRouter();

    router.on("nodeStatusChanged", event => {
        console.log("Node status:", event);
    });

    router.on("replicaSynchronized", event => {
        console.log("Replication completed:", event);
    });

    await runTests(router);

    // Execute concurrent independent reads.
    const reads = await Promise.all(
        [1, 2, 3].map(id =>
            router.read(id, {
                consistency: Consistency.EVENTUAL
            })
        )
    );

    console.log("Concurrent read results:", reads);
    console.log("Node health:", router.healthReport());

    const report = {
        generatedAt: new Date().toISOString(),
        metrics: router.metrics.report(),
        nodes: router.healthReport()
    };

    await fs.writeFile(
        "read_write_optimization_report.json",
        JSON.stringify(report, null, 2),
        { encoding: "utf8", mode: 0o600 }
    );

    console.log("Metrics:", report.metrics);
    console.log("Report saved.");
}

main().catch(error => {
    console.error("Execution failed:", error.message);
    process.exitCode = 1;
});
