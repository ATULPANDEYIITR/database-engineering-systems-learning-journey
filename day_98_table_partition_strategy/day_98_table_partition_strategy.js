"use strict";

/*
 * Table Partition Strategy
 * Event-driven partition management and query planning.
 *
 * Node.js standard library only.
 *
 * Features:
 * - Monthly RANGE partitions
 * - Asynchronous event ingestion
 * - Partition pruning
 * - Query planning
 * - Concurrent batch processing
 * - Retention management
 * - Maintenance events
 * - Operational reporting
 * - Input validation and failure recovery
 */

const fs = require("node:fs/promises");
const { EventEmitter } = require("node:events");

class PartitionError extends Error {}
class MissingPartitionError extends PartitionError {}
class ValidationError extends PartitionError {}
class DuplicateEventError extends PartitionError {}

function validateDate(value) {
    if (typeof value !== "string" ||
        !/^\d{4}-\d{2}-\d{2}$/.test(value)) {
        throw new ValidationError("Date must use YYYY-MM-DD.");
    }

    const parsed = new Date(`${value}T00:00:00Z`);

    if (Number.isNaN(parsed.getTime()) ||
        parsed.toISOString().slice(0, 10) !== value) {
        throw new ValidationError("Invalid calendar date.");
    }

    return value;
}

function monthStart(value) {
    const date = validateDate(value);
    return `${date.slice(0, 7)}-01`;
}

function nextMonth(value) {
    const [year, month] = monthStart(value)
        .split("-")
        .map(Number);

    const next = new Date(Date.UTC(year, month, 1));
    return next.toISOString().slice(0, 10);
}

function monthName(value) {
    return `events_${monthStart(value).slice(0, 7).replace("-", "_")}`;
}

function addMonths(value, count) {
    const [year, month] = monthStart(value)
        .split("-")
        .map(Number);

    const result = new Date(Date.UTC(year, month - 1 + count, 1));
    return result.toISOString().slice(0, 10);
}

function validateEvent(event) {
    if (!event || typeof event !== "object") {
        throw new ValidationError("Event must be an object.");
    }

    if (!Number.isSafeInteger(event.eventId) || event.eventId <= 0) {
        throw new ValidationError("Invalid event ID.");
    }

    if (!Number.isSafeInteger(event.customerId) ||
        event.customerId <= 0) {
        throw new ValidationError("Invalid customer ID.");
    }

    if (!Number.isFinite(event.amount) || event.amount < 0) {
        throw new ValidationError("Invalid amount.");
    }

    if (typeof event.category !== "string" ||
        !event.category.trim()) {
        throw new ValidationError("Category is required.");
    }

    validateDate(event.eventDate);
}

class Partition {
    constructor(startDate) {
        this.startDate = monthStart(startDate);
        this.endDate = nextMonth(this.startDate);
        this.name = monthName(this.startDate);
        this.events = new Map();
        this.indexes = new Set();
        this.createdAt = new Date().toISOString();
    }

    contains(value) {
        return value >= this.startDate && value < this.endDate;
    }

    insert(event) {
        if (!this.contains(event.eventDate)) {
            throw new PartitionError(
                `Event outside partition ${this.name}`
            );
        }

        if (this.events.has(event.eventId)) {
            throw new DuplicateEventError(
                `Duplicate event ID ${event.eventId}`
            );
        }

        this.events.set(event.eventId, Object.freeze({ ...event }));
    }

    get size() {
        return this.events.size;
    }
}

class PartitionManager extends EventEmitter {
    #partitions = new Map();
    #globalEventIds = new Set();
    #retentionMonths;
    #maintenanceLog = [];

    constructor({ retentionMonths = 12 } = {}) {
        super();

        if (!Number.isInteger(retentionMonths) ||
            retentionMonths < 1) {
            throw new ValidationError(
                "Retention must be a positive integer."
            );
        }

        this.#retentionMonths = retentionMonths;
    }

    createPartition(value) {
        const start = monthStart(value);
        const name = monthName(start);

        if (this.#partitions.has(name)) {
            return this.#partitions.get(name);
        }

        const partition = new Partition(start);
        this.#partitions.set(name, partition);

        this.emit("partition:created", {
            name,
            startDate: partition.startDate,
            endDate: partition.endDate
        });

        return partition;
    }

    createRange(start, end) {
        start = validateDate(start);
        end = validateDate(end);

        if (start >= end) {
            throw new ValidationError("Invalid partition range.");
        }

        const created = [];
        let current = monthStart(start);

        while (current < end) {
            created.push(this.createPartition(current).name);
            current = nextMonth(current);
        }

        return created;
    }

    getPartition(eventDate) {
        validateDate(eventDate);

        const name = monthName(eventDate);
        const partition = this.#partitions.get(name);

        if (!partition || !partition.contains(eventDate)) {
            throw new MissingPartitionError(
                `No valid partition for ${eventDate}`
            );
        }

        return partition;
    }

    async insert(event) {
        validateEvent(event);

        if (this.#globalEventIds.has(event.eventId)) {
            throw new DuplicateEventError(
                `Event ${event.eventId} already exists.`
            );
        }

        const partition = this.getPartition(event.eventDate);

        partition.insert(event);
        this.#globalEventIds.add(event.eventId);

        this.emit("event:inserted", {
            eventId: event.eventId,
            partition: partition.name
        });

        return partition.name;
    }

    async insertBatch(events, concurrency = 4) {
        if (!Array.isArray(events) || events.length === 0) {
            throw new ValidationError("A non-empty batch is required.");
        }

        if (!Number.isInteger(concurrency) ||
            concurrency < 1 || concurrency > 32) {
            throw new ValidationError("Concurrency must be 1 to 32.");
        }

        /*
         * Validate all records before processing.
         * A batch is rejected if it contains duplicate identifiers.
         */
        const batchIds = new Set();

        for (const event of events) {
            validateEvent(event);

            if (batchIds.has(event.eventId) ||
                this.#globalEventIds.has(event.eventId)) {
                throw new DuplicateEventError(
                    `Duplicate event ID ${event.eventId}`
                );
            }

            this.getPartition(event.eventDate);
            batchIds.add(event.eventId);
        }

        /*
         * Workers process independent records.
         * A rollback snapshot preserves atomic batch semantics
         * if an unexpected insertion failure occurs.
         */
        const snapshot = new Map(
            [...this.#partitions.entries()].map(
                ([name, partition]) => [
                    name,
                    new Map(partition.events)
                ]
            )
        );

        const oldIds = new Set(this.#globalEventIds);

        try {
            let cursor = 0;

            const worker = async () => {
                while (true) {
                    const index = cursor++;

                    if (index >= events.length) {
                        return;
                    }

                    await this.insert(events[index]);
                }
            };

            await Promise.all(
                Array.from(
                    { length: Math.min(concurrency, events.length) },
                    () => worker()
                )
            );

            this.emit("batch:completed", {
                inserted: events.length
            });

            return events.length;
        } catch (error) {
            for (const [name, partition] of this.#partitions) {
                partition.events = new Map(
                    snapshot.get(name) || []
                );
            }

            this.#globalEventIds = oldIds;

            this.emit("batch:rolled-back", {
                message: error.message
            });

            throw error;
        }
    }

    createIndex(indexName) {
        if (typeof indexName !== "string" ||
            !/^[a-z][a-z0-9_]{0,62}$/.test(indexName)) {
            throw new ValidationError("Invalid index name.");
        }

        for (const partition of this.#partitions.values()) {
            partition.indexes.add(indexName);
        }

        this.emit("index:created", {
            indexName,
            partitions: this.#partitions.size
        });
    }

    planQuery(start, end) {
        start = validateDate(start);
        end = validateDate(end);

        if (start >= end) {
            throw new ValidationError("Invalid query interval.");
        }

        const scanned = [];
        const pruned = [];

        for (const partition of this.#partitions.values()) {
            if (
                partition.startDate < end &&
                partition.endDate > start
            ) {
                scanned.push(partition.name);
            } else {
                pruned.push(partition.name);
            }
        }

        scanned.sort();
        pruned.sort();

        return {
            start,
            end,
            scanned,
            pruned,
            pruningRatio: this.#partitions.size === 0
                ? 0
                : pruned.length / this.#partitions.size
        };
    }

    async query({
        start,
        end,
        category = null,
        minimumAmount = 0
    }) {
        if (!Number.isFinite(minimumAmount) || minimumAmount < 0) {
            throw new ValidationError("Invalid minimum amount.");
        }

        const plan = this.planQuery(start, end);
        const results = [];
        let examined = 0;

        for (const name of plan.scanned) {
            const partition = this.#partitions.get(name);

            for (const event of partition.events.values()) {
                examined++;

                if (event.eventDate < start ||
                    event.eventDate >= end) {
                    continue;
                }

                if (category && event.category !== category) {
                    continue;
                }

                if (event.amount < minimumAmount) {
                    continue;
                }

                results.push(event);
            }
        }

        results.sort((a, b) =>
            a.eventDate.localeCompare(b.eventDate) ||
            a.eventId - b.eventId
        );

        this.emit("query:completed", {
            partitionsScanned: plan.scanned.length,
            rowsExamined: examined,
            rowsReturned: results.length
        });

        return {
            ...plan,
            rowsExamined: examined,
            results
        };
    }

    async maintain(currentDate) {
        validateDate(currentDate);

        const cutoff = addMonths(
            monthStart(currentDate),
            -(this.#retentionMonths - 1)
        );

        const removed = [];

        for (const [name, partition] of this.#partitions) {
            if (partition.endDate <= cutoff) {
                for (const eventId of partition.events.keys()) {
                    this.#globalEventIds.delete(eventId);
                }

                this.#partitions.delete(name);
                removed.push(name);
            }
        }

        const record = {
            operation: "RETENTION",
            cutoff,
            removed,
            timestamp: new Date().toISOString()
        };

        this.#maintenanceLog.push(record);
        this.emit("maintenance:completed", record);

        return record;
    }

    inventory() {
        const partitions = [...this.#partitions.values()]
            .sort((a, b) => a.startDate.localeCompare(b.startDate))
            .map(partition => ({
                name: partition.name,
                start: partition.startDate,
                end: partition.endDate,
                rows: partition.size,
                indexes: [...partition.indexes]
            }));

        return {
            partitionCount: partitions.length,
            totalRows: partitions.reduce(
                (sum, item) => sum + item.rows, 0
            ),
            partitions,
            maintenance: [...this.#maintenanceLog]
        };
    }

    async saveReport(filename) {
        const report = JSON.stringify(this.inventory(), null, 2);

        await fs.writeFile(filename, report, {
            encoding: "utf8",
            flag: "w"
        });
    }
}

function sampleEvents() {
    return [
        [1001, "2026-01-05", 101, 1200, "SALES"],
        [1002, "2026-01-15", 102, 800, "SUPPORT"],
        [1003, "2026-02-03", 103, 2100, "SALES"],
        [1004, "2026-02-19", 104, 500, "FINANCE"],
        [1005, "2026-03-08", 105, 1500, "SALES"],
        [1006, "2026-03-21", 106, 900, "SUPPORT"],
        [1007, "2026-04-11", 107, 3000, "FINANCE"],
        [1008, "2026-04-25", 108, 700, "SALES"],
        [1009, "2026-05-02", 109, 1100, "SALES"],
        [1010, "2026-05-17", 110, 400, "SUPPORT"],
        [1011, "2026-06-06", 111, 1800, "FINANCE"],
        [1012, "2026-06-22", 112, 950, "SALES"]
    ].map(([eventId, eventDate, customerId, amount, category]) => ({
        eventId,
        eventDate,
        customerId,
        amount,
        category
    }));
}

async function main() {
    const manager = new PartitionManager({
        retentionMonths: 4
    });

    manager.on("partition:created", event => {
        console.log("PARTITION CREATED:", event.name);
    });

    manager.on("query:completed", event => {
        console.log("QUERY METRICS:", event);
    });

    manager.on("maintenance:completed", event => {
        console.log("MAINTENANCE:", event);
    });

    manager.on("batch:rolled-back", event => {
        console.error("BATCH ROLLBACK:", event.message);
    });

    manager.createRange("2026-01-01", "2026-07-01");

    manager.createIndex("idx_customer_id");
    manager.createIndex("idx_category");

    await manager.insertBatch(sampleEvents(), 3);

    console.log("\nQUERY: FEBRUARY TO MAY");

    const result = await manager.query({
        start: "2026-02-01",
        end: "2026-05-01"
    });

    console.log("Scanned:", result.scanned);
    console.log("Pruned:", result.pruned);
    console.log("Pruning ratio:",
        `${(result.pruningRatio * 100).toFixed(2)}%`);
    console.log("Returned rows:", result.results.length);

    console.log("\nSALES FILTER");

    const sales = await manager.query({
        start: "2026-01-01",
        end: "2026-07-01",
        category: "SALES",
        minimumAmount: 1000
    });

    console.log("Matching sales:", sales.results);

    // Duplicate input is rejected before the batch changes state.
    try {
        await manager.insertBatch([
            sampleEvents()[0],
            sampleEvents()[1]
        ]);
    } catch (error) {
        console.log("Expected validation failure:", error.message);
    }

    // A missing future partition is an explicit operational failure.
    try {
        await manager.insert({
            eventId: 3000,
            eventDate: "2026-07-10",
            customerId: 200,
            amount: 400,
            category: "SALES"
        });
    } catch (error) {
        console.log("Expected routing failure:", error.message);
    }

    console.log("\nBEFORE MAINTENANCE");
    console.log(JSON.stringify(manager.inventory(), null, 2));

    await manager.maintain("2026-07-15");

    console.log("\nAFTER MAINTENANCE");
    console.log(JSON.stringify(manager.inventory(), null, 2));

    await manager.saveReport("partition_report.json");

    console.log("\nReport saved to partition_report.json");
}

main().catch(error => {
    console.error("Application failure:", error.message);
    process.exitCode = 1;
});
