"use strict";

/*
 * Partitioning Engine
 *
 * Event-driven partition management using:
 * - Range, list, and hash strategies
 * - Map-based partition storage
 * - EventEmitter notifications
 * - Asynchronous batch insertion
 * - Query pruning
 * - Transaction-like batch validation
 * - Partition statistics
 *
 * Runtime: Node.js 18+
 */

const { EventEmitter } = require("node:events");
const { createHash } = require("node:crypto");
const fs = require("node:fs/promises");

class PartitionError extends Error {}
class DuplicateKeyError extends PartitionError {}
class RoutingError extends PartitionError {}

const Strategy = Object.freeze({
    RANGE: "range",
    LIST: "list",
    HASH: "hash"
});

function stableHash(value) {
    const digest = createHash("sha256")
        .update(String(value), "utf8")
        .digest();

    return digest.readUInt32BE(0);
}

function validateIdentifier(value, label) {
    if (typeof value !== "string" || !value.trim()) {
        throw new PartitionError(`${label} must be a non-empty string`);
    }
}

class Partition {
    constructor({
        name,
        strategy,
        lower = null,
        upper = null,
        values = [],
        modulus = 0,
        remainder = 0,
        isDefault = false
    }) {
        validateIdentifier(name, "Partition name");

        this.name = name;
        this.strategy = strategy;
        this.lower = lower;
        this.upper = upper;
        this.values = new Set(values);
        this.modulus = modulus;
        this.remainder = remainder;
        this.isDefault = isDefault;
    }

    matches(key) {
        if (this.isDefault) return false;

        switch (this.strategy) {
            case Strategy.RANGE:
                return key >= this.lower && key < this.upper;

            case Strategy.LIST:
                return this.values.has(key);

            case Strategy.HASH:
                return stableHash(key) % this.modulus === this.remainder;

            default:
                throw new PartitionError("Unsupported strategy");
        }
    }
}

class PartitionEngine extends EventEmitter {
    constructor(strategy) {
        super();

        if (!Object.values(Strategy).includes(strategy)) {
            throw new PartitionError("Invalid partition strategy");
        }

        this.strategy = strategy;
        this.partitions = new Map();
        this.storage = new Map();
        this.recordIndex = new Map();
        this.defaultPartition = null;
        this.nextSequence = 1;
    }

    addPartition(config) {
        const partition = new Partition({
            ...config,
            strategy: this.strategy
        });

        if (this.partitions.has(partition.name)) {
            throw new PartitionError("Partition already exists");
        }

        if (partition.isDefault) {
            if (this.defaultPartition) {
                throw new PartitionError("Default partition already exists");
            }

            this.defaultPartition = partition;
        } else {
            this.validatePartition(partition);
        }

        this.partitions.set(partition.name, partition);
        this.storage.set(partition.name, new Map());

        this.emit("partition:created", {
            name: partition.name,
            strategy: this.strategy
        });

        return partition;
    }

    validatePartition(candidate) {
        const existing = [...this.partitions.values()]
            .filter(p => !p.isDefault);

        if (this.strategy === Strategy.RANGE) {
            if (
                typeof candidate.lower !== "number" ||
                typeof candidate.upper !== "number" ||
                !Number.isFinite(candidate.lower) ||
                !Number.isFinite(candidate.upper) ||
                candidate.lower >= candidate.upper
            ) {
                throw new PartitionError("Invalid range boundaries");
            }

            for (const p of existing) {
                if (
                    candidate.lower < p.upper &&
                    p.lower < candidate.upper
                ) {
                    throw new PartitionError("Overlapping ranges");
                }
            }
        }

        if (this.strategy === Strategy.LIST) {
            if (candidate.values.size === 0) {
                throw new PartitionError("List cannot be empty");
            }

            for (const p of existing) {
                for (const value of candidate.values) {
                    if (p.values.has(value)) {
                        throw new PartitionError("Duplicate list value");
                    }
                }
            }
        }

        if (this.strategy === Strategy.HASH) {
            if (
                !Number.isInteger(candidate.modulus) ||
                candidate.modulus <= 0 ||
                !Number.isInteger(candidate.remainder) ||
                candidate.remainder < 0 ||
                candidate.remainder >= candidate.modulus
            ) {
                throw new PartitionError("Invalid hash configuration");
            }

            for (const p of existing) {
                if (p.modulus !== candidate.modulus) {
                    throw new PartitionError("Hash modulus mismatch");
                }

                if (p.remainder === candidate.remainder) {
                    throw new PartitionError("Duplicate hash remainder");
                }
            }
        }
    }

    route(key) {
        if (key === null || key === undefined) {
            throw new RoutingError("Partition key cannot be null");
        }

        for (const partition of this.partitions.values()) {
            if (partition.matches(key)) {
                return partition;
            }
        }

        if (this.defaultPartition) return this.defaultPartition;

        throw new RoutingError(`No partition for key ${key}`);
    }

    createRecord(key, payload = {}) {
        if (
            typeof payload !== "object" ||
            payload === null ||
            Array.isArray(payload)
        ) {
            throw new PartitionError("Payload must be an object");
        }

        return Object.freeze({
            id: this.nextSequence++,
            key,
            payload: Object.freeze({ ...payload }),
            createdAt: new Date().toISOString()
        });
    }

    insert(record) {
        if (!record || !Number.isSafeInteger(record.id) || record.id <= 0) {
            throw new PartitionError("Invalid record ID");
        }

        if (this.recordIndex.has(record.id)) {
            throw new DuplicateKeyError("Duplicate record ID");
        }

        const partition = this.route(record.key);

        this.storage.get(partition.name).set(record.id, record);
        this.recordIndex.set(record.id, partition.name);

        this.emit("record:inserted", {
            id: record.id,
            partition: partition.name
        });

        return partition.name;
    }

    async insertBatch(records) {
        if (!Array.isArray(records)) {
            throw new PartitionError("Batch must be an array");
        }

        // Validate the complete batch before modifying storage.
        const ids = new Set();
        const prepared = [];

        for (const record of records) {
            if (
                !record ||
                !Number.isSafeInteger(record.id) ||
                record.id <= 0
            ) {
                throw new PartitionError("Invalid batch record");
            }

            if (ids.has(record.id) || this.recordIndex.has(record.id)) {
                throw new DuplicateKeyError("Duplicate batch ID");
            }

            ids.add(record.id);
            prepared.push({
                record,
                partition: this.route(record.key)
            });
        }

        // Commit only after every record has passed validation.
        for (const item of prepared) {
            this.storage.get(item.partition.name)
                .set(item.record.id, item.record);

            this.recordIndex.set(
                item.record.id,
                item.partition.name
            );
        }

        this.emit("batch:inserted", {
            count: prepared.length
        });

        return prepared.length;
    }

    query(predicate = () => true, partitionNames = null) {
        const names = partitionNames ??
            [...this.partitions.keys()];

        const result = [];

        for (const name of names) {
            if (!this.storage.has(name)) {
                throw new PartitionError(`Unknown partition ${name}`);
            }

            for (const record of this.storage.get(name).values()) {
                if (predicate(record)) result.push(record);
            }
        }

        return result.sort((a, b) => a.id - b.id);
    }

    pruneRange(lower, upper) {
        if (this.strategy !== Strategy.RANGE) {
            throw new PartitionError("Range pruning unavailable");
        }

        if (lower >= upper) {
            throw new PartitionError("Invalid query boundaries");
        }

        return [...this.partitions.values()]
            .filter(p =>
                p.isDefault ||
                (p.lower < upper && lower < p.upper)
            )
            .map(p => p.name);
    }

    moveRecord(id, newKey) {
        const oldName = this.recordIndex.get(id);

        if (!oldName) {
            throw new RoutingError("Record does not exist");
        }

        const target = this.route(newKey);
        const oldStorage = this.storage.get(oldName);
        const record = oldStorage.get(id);

        const updated = Object.freeze({
            ...record,
            key: newKey
        });

        if (target.name !== oldName) {
            oldStorage.delete(id);
            this.storage.get(target.name).set(id, updated);
        } else {
            oldStorage.set(id, updated);
        }

        this.recordIndex.set(id, target.name);

        this.emit("record:moved", {
            id,
            from: oldName,
            to: target.name
        });

        return target.name;
    }

    delete(id) {
        const name = this.recordIndex.get(id);

        if (!name) return false;

        this.storage.get(name).delete(id);
        this.recordIndex.delete(id);

        this.emit("record:deleted", { id, partition: name });
        return true;
    }

    statistics() {
        return [...this.partitions.values()].map(p => ({
            name: p.name,
            strategy: p.strategy,
            records: this.storage.get(p.name).size,
            default: p.isDefault
        }));
    }

    async exportJSON(filename) {
        const data = {
            strategy: this.strategy,
            records: this.query()
        };

        await fs.writeFile(
            filename,
            JSON.stringify(data, null, 2),
            { encoding: "utf8", flag: "wx" }
        );
    }
}

function buildRangeEngine() {
    const engine = new PartitionEngine(Strategy.RANGE);

    engine.addPartition({
        name: "sales_q1",
        lower: 0,
        upper: 1000
    });

    engine.addPartition({
        name: "sales_q2",
        lower: 1000,
        upper: 2000
    });

    engine.addPartition({
        name: "sales_q3",
        lower: 2000,
        upper: 3000
    });

    engine.addPartition({
        name: "sales_default",
        isDefault: true
    });

    return engine;
}

function buildListEngine() {
    const engine = new PartitionEngine(Strategy.LIST);

    engine.addPartition({
        name: "north",
        values: ["DELHI", "LUCKNOW", "CHANDIGARH"]
    });

    engine.addPartition({
        name: "south",
        values: ["CHENNAI", "BENGALURU", "HYDERABAD"]
    });

    engine.addPartition({
        name: "other",
        isDefault: true
    });

    return engine;
}

function buildHashEngine() {
    const engine = new PartitionEngine(Strategy.HASH);

    for (let remainder = 0; remainder < 4; remainder++) {
        engine.addPartition({
            name: `tenant_${remainder}`,
            modulus: 4,
            remainder
        });
    }

    return engine;
}

async function main() {
    const ranges = buildRangeEngine();

    ranges.on("record:inserted", event => {
        console.log("INSERT EVENT:", event);
    });

    ranges.on("batch:inserted", event => {
        console.log("BATCH EVENT:", event);
    });

    await ranges.insertBatch([
        ranges.createRecord(100, { amount: 5000 }),
        ranges.createRecord(1100, { amount: 7000 }),
        ranges.createRecord(2100, { amount: 9000 }),
        ranges.createRecord(3500, { amount: 12000 })
    ]);

    console.log("\nRANGE PRUNING");
    const selected = ranges.pruneRange(900, 2200);
    console.log(selected);

    console.log(
        "QUERY:",
        ranges.query(
            record => record.key >= 900 && record.key < 2200,
            selected
        )
    );

    console.log("\nLIST PARTITIONING");

    const lists = buildListEngine();

    for (const city of ["DELHI", "LUCKNOW", "MUMBAI", "GOA"]) {
        const record = lists.createRecord(city, { orders: 100 });
        console.log(city, lists.insert(record));
    }

    console.log("\nHASH PARTITIONING");

    const hashes = buildHashEngine();

    for (let tenant = 101; tenant <= 108; tenant++) {
        console.log(
            tenant,
            hashes.insert(hashes.createRecord(tenant, { active: true }))
        );
    }

    console.log("\nSTATISTICS");
    console.table(hashes.statistics());

    console.log("\nMOVE AND DELETE");

    hashes.moveRecord(101, 205);
    console.log("Deleted:", hashes.delete(102));

    console.log("\nVALIDATION");

    try {
        hashes.insert({
            id: 999,
            key: null,
            payload: {}
        });
    } catch (error) {
        console.log("Expected failure:", error.message);
    }

    try {
        ranges.addPartition({
            name: "invalid_overlap",
            lower: 500,
            upper: 1500
        });
    } catch (error) {
        console.log("Expected failure:", error.message);
    }

    const batchEngine = buildRangeEngine();

    try {
        await batchEngine.insertBatch([
            { id: 1, key: 100, payload: {} },
            { id: 2, key: null, payload: {} }
        ]);
    } catch (error) {
        console.log("Batch rejected:", error.message);
    }

    console.log(
        "Records after rejected batch:",
        batchEngine.query().length
    );
}

main().catch(error => {
    console.error("Application failure:", error.message);
    process.exitCode = 1;
});
