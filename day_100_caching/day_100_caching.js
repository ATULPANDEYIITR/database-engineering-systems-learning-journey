"use strict";

/*
 * Caching Systems: Event-driven application caching.
 *
 * Features:
 * - TTL expiration
 * - LRU eviction
 * - Cache-aside
 * - Read-through loading
 * - Write-through persistence
 * - Asynchronous cache stampede protection
 * - Event-driven invalidation
 * - Namespace invalidation
 * - Cache metrics
 * - Redis-style key operations
 *
 * Runtime: Node.js 18+
 */

const { EventEmitter } = require("node:events");
const { performance } = require("node:perf_hooks");
const crypto = require("node:crypto");

class CacheError extends Error {
    constructor(message) {
        super(message);
        this.name = "CacheError";
    }
}

class CacheValidationError extends CacheError {
    constructor(message) {
        super(message);
        this.name = "CacheValidationError";
    }
}

class CacheEntry {
    constructor(value, expiresAt, version) {
        this.value = structuredClone(value);
        this.expiresAt = expiresAt;
        this.version = version;
        this.createdAt = performance.now();
    }

    expired(now) {
        return this.expiresAt !== null && now >= this.expiresAt;
    }
}

class ApplicationCache extends EventEmitter {
    constructor({ capacity = 1000, defaultTTL = 60000 } = {}) {
        super();

        if (!Number.isInteger(capacity) || capacity <= 0) {
            throw new CacheValidationError(
                "Capacity must be a positive integer"
            );
        }

        if (
            defaultTTL !== null &&
            (!Number.isFinite(defaultTTL) || defaultTTL <= 0)
        ) {
            throw new CacheValidationError(
                "TTL must be positive or null"
            );
        }

        this.capacity = capacity;
        this.defaultTTL = defaultTTL;

        // Map preserves insertion order and supports O(1) average lookup.
        this.entries = new Map();

        // Concurrent loaders for the same key share one Promise.
        this.inFlight = new Map();

        this.metrics = {
            hits: 0,
            misses: 0,
            writes: 0,
            evictions: 0,
            expirations: 0,
            invalidations: 0,
            loaderErrors: 0
        };
    }

    validateKey(key) {
        if (
            typeof key !== "string" ||
            key.trim().length === 0 ||
            key.length > 512
        ) {
            throw new CacheValidationError(
                "Key must be a non-empty string of at most 512 characters"
            );
        }
    }

    get(key) {
        this.validateKey(key);

        const entry = this.entries.get(key);

        if (!entry) {
            this.metrics.misses++;
            return undefined;
        }

        const now = performance.now();

        if (entry.expired(now)) {
            this.entries.delete(key);
            this.metrics.expirations++;
            this.metrics.misses++;

            this.emit("expired", { key });
            return undefined;
        }

        // Moving the key to the end marks it most recently used.
        this.entries.delete(key);
        this.entries.set(key, entry);

        this.metrics.hits++;

        return structuredClone(entry.value);
    }

    set(key, value, ttl = this.defaultTTL) {
        this.validateKey(key);

        if (
            ttl !== null &&
            (!Number.isFinite(ttl) || ttl <= 0)
        ) {
            throw new CacheValidationError(
                "TTL must be positive or null"
            );
        }

        // Restrict cache values to structured-cloneable data.
        let safeValue;

        try {
            safeValue = structuredClone(value);
        } catch {
            throw new CacheValidationError(
                "Value cannot be structured-cloned"
            );
        }

        const previous = this.entries.get(key);
        const expiresAt = ttl === null
            ? null
            : performance.now() + ttl;

        this.entries.delete(key);

        this.entries.set(
            key,
            new CacheEntry(
                safeValue,
                expiresAt,
                previous ? previous.version + 1 : 1
            )
        );

        this.metrics.writes++;

        while (this.entries.size > this.capacity) {
            const oldestKey = this.entries.keys().next().value;
            this.entries.delete(oldestKey);

            this.metrics.evictions++;

            this.emit("evicted", { key: oldestKey });
        }

        this.emit("set", { key });

        return true;
    }

    delete(key) {
        this.validateKey(key);

        const deleted = this.entries.delete(key);

        if (deleted) {
            this.metrics.invalidations++;
            this.emit("invalidated", { key });
        }

        return deleted;
    }

    invalidateNamespace(namespace) {
        if (
            typeof namespace !== "string" ||
            namespace.length === 0
        ) {
            throw new CacheValidationError(
                "Namespace must be non-empty"
            );
        }

        const prefix = `${namespace}:`;
        let deleted = 0;

        for (const key of this.entries.keys()) {
            if (key.startsWith(prefix)) {
                this.entries.delete(key);
                deleted++;
            }
        }

        this.metrics.invalidations += deleted;

        this.emit("namespaceInvalidated", {
            namespace,
            deleted
        });

        return deleted;
    }

    async getOrLoad(key, loader, ttl = this.defaultTTL) {
        this.validateKey(key);

        if (typeof loader !== "function") {
            throw new CacheValidationError(
                "Loader must be a function"
            );
        }

        const cached = this.get(key);

        if (cached !== undefined) {
            return cached;
        }

        const existingPromise = this.inFlight.get(key);

        if (existingPromise) {
            return structuredClone(await existingPromise);
        }

        // Promise registration happens before yielding control.
        const loading = (async () => {
            try {
                const value = await loader();

                if (value === undefined) {
                    throw new CacheError(
                        "Loader returned undefined"
                    );
                }

                this.set(key, value, ttl);

                return value;
            } catch (error) {
                this.metrics.loaderErrors++;
                this.emit("loaderError", {
                    key,
                    message: error.message
                });

                throw error;
            } finally {
                this.inFlight.delete(key);
            }
        })();

        this.inFlight.set(key, loading);

        return structuredClone(await loading);
    }

    cleanup() {
        const now = performance.now();
        let removed = 0;

        for (const [key, entry] of this.entries) {
            if (entry.expired(now)) {
                this.entries.delete(key);
                this.metrics.expirations++;
                removed++;
            }
        }

        return removed;
    }

    getStats() {
        const total = this.metrics.hits + this.metrics.misses;

        return {
            ...this.metrics,
            size: this.entries.size,
            capacity: this.capacity,
            hitRate: total
                ? this.metrics.hits / total
                : 0,
            inFlightLoads: this.inFlight.size
        };
    }
}

class SimulatedDatabase {
    constructor() {
        this.records = new Map();
        this.readCount = 0;
        this.writeCount = 0;
    }

    async read(key) {
        this.readCount++;

        // Simulate network or disk latency.
        await new Promise(resolve => setTimeout(resolve, 10));

        const value = this.records.get(key);

        return value === undefined
            ? undefined
            : structuredClone(value);
    }

    async write(key, value) {
        this.records.set(key, structuredClone(value));
        this.writeCount++;
    }

    async delete(key) {
        return this.records.delete(key);
    }
}

class CacheAsideRepository extends EventEmitter {
    constructor(database, cache) {
        super();

        this.database = database;
        this.cache = cache;

        this.cache.on("invalidated", event => {
            this.emit("cacheInvalidated", event);
        });
    }

    async find(key) {
        return this.cache.getOrLoad(
            key,
            () => this.database.read(key)
        );
    }

    async update(key, value) {
        // Persist first. Invalidate after successful persistence.
        await this.database.write(key, value);

        this.cache.delete(key);

        this.emit("recordUpdated", { key });
    }

    async remove(key) {
        const deleted = await this.database.delete(key);

        this.cache.delete(key);

        return deleted;
    }
}

class ReadThroughCache {
    constructor(database, cache) {
        this.database = database;
        this.cache = cache;
    }

    async read(key) {
        return this.cache.getOrLoad(
            key,
            () => this.database.read(key)
        );
    }
}

class WriteThroughCache {
    constructor(database, cache) {
        this.database = database;
        this.cache = cache;
    }

    async write(key, value) {
        await this.database.write(key, value);
        this.cache.set(key, value);
    }

    async read(key) {
        return this.cache.getOrLoad(
            key,
            () => this.database.read(key)
        );
    }
}

class RedisStyleCache {
    constructor(cache) {
        this.cache = cache;
    }

    async get(key) {
        return this.cache.get(key);
    }

    async set(key, value, ttlMilliseconds = null) {
        return this.cache.set(
            key,
            value,
            ttlMilliseconds
        );
    }

    async del(key) {
        return this.cache.delete(key);
    }

    async exists(key) {
        return this.cache.get(key) !== undefined;
    }

    async incr(key) {
        const current = this.cache.get(key) ?? 0;

        if (!Number.isSafeInteger(current)) {
            throw new CacheValidationError(
                "INCR requires a safe integer"
            );
        }

        const next = current + 1;

        if (!Number.isSafeInteger(next)) {
            throw new CacheValidationError(
                "Counter overflow"
            );
        }

        this.cache.set(key, next, null);

        return next;
    }

    async getOrCreateToken() {
        return crypto.randomUUID();
    }
}

async function runDemonstration() {
    console.log("=== APPLICATION CACHING ===");

    const database = new SimulatedDatabase();

    const cache = new ApplicationCache({
        capacity: 100,
        defaultTTL: 30000
    });

    database.records.set("product:101", {
        id: 101,
        name: "Laptop",
        price: 75000
    });

    const repository = new CacheAsideRepository(
        database,
        cache
    );

    const first = await repository.find("product:101");
    const second = await repository.find("product:101");

    console.log("First read:", first);
    console.log("Second read:", second);
    console.log("Database reads:", database.readCount);

    console.log("\n=== INVALIDATION ===");

    await repository.update("product:101", {
        id: 101,
        name: "Laptop Pro",
        price: 95000
    });

    console.log(
        "Updated record:",
        await repository.find("product:101")
    );

    console.log("\n=== STAMPEDE PROTECTION ===");

    const concurrentDatabase = new SimulatedDatabase();

    concurrentDatabase.records.set("report:1", {
        name: "Annual Report"
    });

    const concurrentCache = new ApplicationCache({
        capacity: 100
    });

    const concurrentRepository = new CacheAsideRepository(
        concurrentDatabase,
        concurrentCache
    );

    const requests = Array.from(
        { length: 20 },
        () => concurrentRepository.find("report:1")
    );

    const results = await Promise.all(requests);

    console.log("Completed requests:", results.length);
    console.log(
        "Database reads:",
        concurrentDatabase.readCount
    );

    console.log("\n=== READ-THROUGH ===");

    const readThrough = new ReadThroughCache(
        database,
        new ApplicationCache()
    );

    console.log(
        "Read-through result:",
        await readThrough.read("product:101")
    );

    console.log("\n=== WRITE-THROUGH ===");

    const writeThrough = new WriteThroughCache(
        database,
        new ApplicationCache()
    );

    await writeThrough.write("product:102", {
        id: 102,
        name: "Monitor",
        price: 18000
    });

    console.log(
        "Write-through result:",
        await writeThrough.read("product:102")
    );

    console.log("\n=== REDIS-STYLE OPERATIONS ===");

    const redis = new RedisStyleCache(cache);

    await redis.set("session:100", {
        userId: 100,
        role: "admin"
    }, 60000);

    console.log("GET:", await redis.get("session:100"));
    console.log("EXISTS:", await redis.exists("session:100"));

    await redis.set("counter:visits", 0, null);

    console.log("INCR:", await redis.incr("counter:visits"));
    console.log("INCR:", await redis.incr("counter:visits"));

    console.log(
        "Generated token:",
        await redis.getOrCreateToken()
    );

    console.log("\n=== NAMESPACE INVALIDATION ===");

    cache.set("catalog:1", { id: 1 });
    cache.set("catalog:2", { id: 2 });
    cache.set("profile:1", { id: 1 });

    console.log(
        "Deleted catalog entries:",
        cache.invalidateNamespace("catalog")
    );

    console.log("\n=== CACHE METRICS ===");

    console.log(JSON.stringify(cache.getStats(), null, 2));

    console.log("\nAll JavaScript caching demonstrations passed.");
}

runDemonstration().catch(error => {
    console.error("Application failure:", error);
    process.exitCode = 1;
});
