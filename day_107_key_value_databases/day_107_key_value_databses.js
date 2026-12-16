"use strict";

/**
 * Key-Value Database: Architecture and Access Patterns
 *
 * Features:
 * - SET, GET, DELETE, EXISTS
 * - Atomic insert-if-absent
 * - Compare-and-set
 * - TTL expiration
 * - Prefix queries
 * - Pagination
 * - Capacity management
 *
 * Requires Node.js 18+.
 */

const { performance } = require("node:perf_hooks");

class KeyValueDatabase {
    constructor(maxEntries = 100000) {
        if (!Number.isSafeInteger(maxEntries) || maxEntries <= 0) {
            throw new TypeError("maxEntries must be a positive safe integer");
        }

        this.data = new Map();
        this.maxEntries = maxEntries;
    }

    validateKey(key) {
        if (typeof key !== "string") {
            throw new TypeError("Key must be a string");
        }

        if (key.length === 0 || key.length > 512 || key.includes("\0")) {
            throw new RangeError("Invalid key");
        }
    }

    validateValue(value) {
        if (typeof value !== "string") {
            throw new TypeError("Value must be a string");
        }

        if (Buffer.byteLength(value, "utf8") > 1048576) {
            throw new RangeError("Value exceeds 1 MB");
        }
    }

    validateTTL(ttl) {
        if (ttl === undefined || ttl === null) {
            return null;
        }

        if (typeof ttl !== "number" || !Number.isFinite(ttl) || ttl <= 0) {
            throw new RangeError("TTL must be a positive finite number");
        }

        return performance.now() + ttl * 1000;
    }

    getLiveEntry(key) {
        const entry = this.data.get(key);

        if (!entry) {
            return undefined;
        }

        if (
            entry.expiresAt !== null &&
            performance.now() >= entry.expiresAt
        ) {
            this.data.delete(key);
            return undefined;
        }

        return entry;
    }

    set(key, value, ttl = null) {
        this.validateKey(key);
        this.validateValue(value);

        const expiresAt = this.validateTTL(ttl);
        const existing = this.getLiveEntry(key);

        if (!existing && this.data.size >= this.maxEntries) {
            throw new Error("Database capacity reached");
        }

        this.data.set(key, { value, expiresAt });
    }

    get(key) {
        this.validateKey(key);

        const entry = this.getLiveEntry(key);
        return entry ? entry.value : null;
    }

    delete(key) {
        this.validateKey(key);

        this.getLiveEntry(key);
        return this.data.delete(key);
    }

    exists(key) {
        this.validateKey(key);
        return this.getLiveEntry(key) !== undefined;
    }

    setIfAbsent(key, value, ttl = null) {
        this.validateKey(key);
        this.validateValue(value);

        const expiresAt = this.validateTTL(ttl);

        if (this.getLiveEntry(key)) {
            return false;
        }

        if (this.data.size >= this.maxEntries) {
            throw new Error("Database capacity reached");
        }

        this.data.set(key, { value, expiresAt });
        return true;
    }

    compareAndSet(key, expected, replacement) {
        this.validateKey(key);
        this.validateValue(expected);
        this.validateValue(replacement);

        const entry = this.getLiveEntry(key);

        if (!entry || entry.value !== expected) {
            return false;
        }

        this.data.set(key, {
            value: replacement,
            expiresAt: entry.expiresAt
        });

        return true;
    }

    getByPrefix(prefix, limit = 100, offset = 0) {
        if (typeof prefix !== "string") {
            throw new TypeError("Prefix must be a string");
        }

        if (!Number.isSafeInteger(limit) || limit < 0) {
            throw new RangeError("Invalid limit");
        }

        if (!Number.isSafeInteger(offset) || offset < 0) {
            throw new RangeError("Invalid offset");
        }

        this.removeExpired();

        return Array.from(this.data.entries())
            .filter(([key]) => key.startsWith(prefix))
            .sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
            .slice(offset, offset + limit)
            .map(([key, entry]) => [key, entry.value]);
    }

    removeExpired() {
        const now = performance.now();

        for (const [key, entry] of this.data) {
            if (entry.expiresAt !== null && entry.expiresAt <= now) {
                this.data.delete(key);
            }
        }
    }

    count() {
        this.removeExpired();
        return this.data.size;
    }

    clear() {
        this.data.clear();
    }
}

function runTests() {
    const db = new KeyValueDatabase(1000);

    db.set("user:101", "Alice");
    db.set("user:102", "Bob");

    console.assert(db.get("user:101") === "Alice");
    console.assert(db.get("missing") === null);
    console.assert(db.exists("user:102"));

    console.assert(!db.setIfAbsent("user:101", "Charlie"));
    console.assert(db.setIfAbsent("user:103", "Charlie"));

    console.assert(
        db.compareAndSet("user:101", "Alice", "Updated Alice")
    );

    console.assert(
        !db.compareAndSet("user:101", "Alice", "Another Value")
    );

    db.set("session:101", "active", 0.05);
    console.assert(db.exists("session:101"));

    return new Promise((resolve) => {
        setTimeout(() => {
            console.assert(!db.exists("session:101"));

            const users = db.getByPrefix("user:");

            console.assert(users.length === 3);
            console.assert(db.delete("user:102"));
            console.assert(!db.exists("user:102"));

            console.log("All tests passed.");
            console.log("Remaining entries:", db.count());

            resolve();
        }, 100);
    });
}

async function main() {
    await runTests();

    const database = new KeyValueDatabase();

    database.set("product:1", "Laptop");
    database.set("product:2", "Keyboard");
    database.set("config:theme", "dark");

    console.log("\nKey-value database demonstration");

    console.log("GET product:1:", database.get("product:1"));
    console.log("EXISTS product:2:", database.exists("product:2"));
    console.log("PREFIX product:", database.getByPrefix("product:"));
    console.log("TOTAL ENTRIES:", database.count());
}

main().catch((error) => {
    console.error("Database execution failed:", error.message);
    process.exitCode = 1;
});
