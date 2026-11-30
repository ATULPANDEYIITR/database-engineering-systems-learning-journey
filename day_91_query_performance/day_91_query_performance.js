'use strict';

/**
 * Query Performance Monitoring and Bottleneck Detection
 *
 * Event-driven Node.js implementation.
 * Requires Node.js 18 or later.
 * No external dependencies.
 */

const { EventEmitter } = require('node:events');
const crypto = require('node:crypto');
const fs = require('node:fs/promises');

const Severity = Object.freeze({
    LOW: 'LOW',
    MEDIUM: 'MEDIUM',
    HIGH: 'HIGH',
    CRITICAL: 'CRITICAL'
});

const Bottleneck = Object.freeze({
    SLOW_EXECUTION: 'SLOW_EXECUTION',
    HIGH_FREQUENCY: 'HIGH_FREQUENCY',
    HIGH_TOTAL_TIME: 'HIGH_TOTAL_TIME',
    HIGH_VARIANCE: 'HIGH_VARIANCE',
    HIGH_CPU: 'HIGH_CPU',
    HIGH_WAIT: 'HIGH_WAIT',
    HIGH_READS: 'HIGH_READS',
    LARGE_RESULT_SET: 'LARGE_RESULT_SET',
    HIGH_ERROR_RATE: 'HIGH_ERROR_RATE'
});

class ValidationError extends Error {
    constructor(message) {
        super(message);
        this.name = 'ValidationError';
    }
}

class QueryEvent {
    constructor({
        id,
        sql,
        durationMs,
        rowsReturned = 0,
        cpuMs = 0,
        waitMs = 0,
        logicalReads = 0,
        physicalReads = 0,
        database = 'application_db',
        error = null,
        timestamp = Date.now()
    }) {
        if (typeof id !== 'string' || !id.trim()) {
            throw new ValidationError('Query ID is required');
        }

        if (typeof sql !== 'string' || !sql.trim()) {
            throw new ValidationError('SQL is required');
        }

        const metrics = {
            durationMs,
            rowsReturned,
            cpuMs,
            waitMs,
            logicalReads,
            physicalReads,
            timestamp
        };

        for (const [name, value] of Object.entries(metrics)) {
            if (!Number.isFinite(value) || value < 0) {
                throw new ValidationError(
                    `Invalid metric: ${name}`
                );
            }
        }

        this.id = id;
        this.sql = sql;
        this.durationMs = durationMs;
        this.rowsReturned = rowsReturned;
        this.cpuMs = cpuMs;
        this.waitMs = waitMs;
        this.logicalReads = logicalReads;
        this.physicalReads = physicalReads;
        this.database = database;
        this.error = error;
        this.timestamp = timestamp;

        Object.freeze(this);
    }
}

class QueryFingerprint {
    static normalize(sql) {
        return sql
            .replace(/\/\*[\s\S]*?\*\//g, ' ')
            .replace(/--[^\n]*/g, ' ')
            .replace(/'(?:''|[^'])*'/g, '?')
            .replace(/\b\d+(?:\.\d+)?\b/g, '?')
            .replace(/\s+/g, ' ')
            .trim()
            .toLowerCase();
    }

    static create(sql) {
        return crypto
            .createHash('sha256')
            .update(this.normalize(sql))
            .digest('hex')
            .slice(0, 16);
    }
}

class QueryPolicy {
    constructor(options = {}) {
        this.slowMs = options.slowMs ?? 500;
        this.criticalMs = options.criticalMs ?? 2000;
        this.frequencyLimit = options.frequencyLimit ?? 100;
        this.totalTimeLimitMs = options.totalTimeLimitMs ?? 10000;
        this.varianceLimitMs = options.varianceLimitMs ?? 500;
        this.cpuLimitMs = options.cpuLimitMs ?? 1000;
        this.waitLimitMs = options.waitLimitMs ?? 500;
        this.readLimit = options.readLimit ?? 100000;
        this.resultLimit = options.resultLimit ?? 10000;
        this.errorRateLimit = options.errorRateLimit ?? 0.05;

        for (const [key, value] of Object.entries(this)) {
            if (!Number.isFinite(value) || value < 0) {
                throw new ValidationError(
                    `Invalid policy threshold: ${key}`
                );
            }
        }

        if (this.criticalMs < this.slowMs) {
            throw new ValidationError(
                'Critical threshold must be >= slow threshold'
            );
        }

        if (this.errorRateLimit > 1) {
            throw new ValidationError(
                'Error rate must be between 0 and 1'
            );
        }

        Object.freeze(this);
    }
}

class QueryMetrics {
    static percentile(values, percentile) {
        if (values.length === 0) return 0;

        const sorted = [...values].sort((a, b) => a - b);
        const position = (sorted.length - 1) * percentile;
        const lower = Math.floor(position);
        const upper = Math.ceil(position);

        if (lower === upper) return sorted[lower];

        return sorted[lower] +
            (sorted[upper] - sorted[lower]) *
            (position - lower);
    }

    static calculate(events, policy) {
        const durations = events.map(e => e.durationMs);

        const count = events.length;
        const total = durations.reduce((a, b) => a + b, 0);
        const average = total / count;

        const variance = durations.reduce(
            (sum, value) => sum + (value - average) ** 2,
            0
        ) / count;

        const p95 = this.percentile(durations, 0.95);

        const totalRows = events.reduce(
            (sum, e) => sum + e.rowsReturned,
            0
        );

        const cpu = events.reduce(
            (sum, e) => sum + e.cpuMs,
            0
        );

        const waits = events.reduce(
            (sum, e) => sum + e.waitMs,
            0
        );

        const logicalReads = events.reduce(
            (sum, e) => sum + e.logicalReads,
            0
        );

        const physicalReads = events.reduce(
            (sum, e) => sum + e.physicalReads,
            0
        );

        const errors = events.filter(e => e.error !== null).length;

        const bottlenecks = new Set();

        if (Math.max(...durations) >= policy.slowMs) {
            bottlenecks.add(Bottleneck.SLOW_EXECUTION);
        }

        if (count >= policy.frequencyLimit) {
            bottlenecks.add(Bottleneck.HIGH_FREQUENCY);
        }

        if (total >= policy.totalTimeLimitMs) {
            bottlenecks.add(Bottleneck.HIGH_TOTAL_TIME);
        }

        if (Math.sqrt(variance) >= policy.varianceLimitMs) {
            bottlenecks.add(Bottleneck.HIGH_VARIANCE);
        }

        if (cpu >= policy.cpuLimitMs) {
            bottlenecks.add(Bottleneck.HIGH_CPU);
        }

        if (waits >= policy.waitLimitMs) {
            bottlenecks.add(Bottleneck.HIGH_WAIT);
        }

        if (
            logicalReads >= policy.readLimit ||
            physicalReads >= policy.readLimit / 10
        ) {
            bottlenecks.add(Bottleneck.HIGH_READS);
        }

        if (totalRows / count >= policy.resultLimit) {
            bottlenecks.add(Bottleneck.LARGE_RESULT_SET);
        }

        if (errors / count >= policy.errorRateLimit && errors > 0) {
            bottlenecks.add(Bottleneck.HIGH_ERROR_RATE);
        }

        let severity = Severity.LOW;

        if (Math.max(...durations) >= policy.criticalMs) {
            severity = Severity.CRITICAL;
        } else if (
            Math.max(...durations) >= policy.slowMs ||
            bottlenecks.has(Bottleneck.HIGH_TOTAL_TIME)
        ) {
            severity = Severity.HIGH;
        } else if (bottlenecks.size > 0) {
            severity = Severity.MEDIUM;
        }

        return Object.freeze({
            executions: count,
            totalTimeMs: Number(total.toFixed(2)),
            averageTimeMs: Number(average.toFixed(2)),
            p95TimeMs: Number(p95.toFixed(2)),
            maximumTimeMs: Math.max(...durations),
            standardDeviationMs: Number(
                Math.sqrt(variance).toFixed(2)
            ),
            totalRows,
            cpuMs: cpu,
            waitMs: waits,
            logicalReads,
            physicalReads,
            errors,
            severity,
            bottlenecks: [...bottlenecks]
        });
    }
}

class RecommendationService {
    static evaluate(sql, metrics) {
        const recommendations = [];
        const normalized = sql.toLowerCase();

        if (/\bselect\s+\*/.test(normalized)) {
            recommendations.push(
                'Replace SELECT * with explicit column selection.'
            );
        }

        if (/like\s+['"]%/.test(normalized)) {
            recommendations.push(
                'Investigate full-text or trigram indexes for leading wildcards.'
            );
        }

        if (/\boffset\s+\d+/.test(normalized)) {
            recommendations.push(
                'Consider keyset pagination for large offsets.'
            );
        }

        if (/\bjoin\b/.test(normalized)) {
            recommendations.push(
                'Inspect join cardinality and indexes on join keys.'
            );
        }

        if (metrics.bottlenecks.includes(Bottleneck.HIGH_FREQUENCY)) {
            recommendations.push(
                'Evaluate request batching and application caching.'
            );
        }

        if (metrics.bottlenecks.includes(Bottleneck.HIGH_VARIANCE)) {
            recommendations.push(
                'Investigate parameter sensitivity, data skew, and lock contention.'
            );
        }

        if (metrics.bottlenecks.includes(Bottleneck.HIGH_WAIT)) {
            recommendations.push(
                'Inspect database wait events, locks, and connection contention.'
            );
        }

        if (metrics.bottlenecks.includes(Bottleneck.HIGH_READS)) {
            recommendations.push(
                'Inspect the execution plan for unnecessary table or index reads.'
            );
        }

        if (metrics.bottlenecks.includes(Bottleneck.LARGE_RESULT_SET)) {
            recommendations.push(
                'Reduce transferred rows through filtering and pagination.'
            );
        }

        if (recommendations.length === 0) {
            recommendations.push(
                'Continue monitoring with the current performance policy.'
            );
        }

        return recommendations;
    }
}

class QueryMonitor extends EventEmitter {
    #groups = new Map();
    #events = [];
    #policy;
    #maxEvents;

    constructor(policy = new QueryPolicy(), maxEvents = 100000) {
        super();

        if (!Number.isInteger(maxEvents) || maxEvents < 1) {
            throw new ValidationError(
                'Maximum event count must be positive'
            );
        }

        this.#policy = policy;
        this.#maxEvents = maxEvents;
    }

    record(input) {
        const event = input instanceof QueryEvent
            ? input
            : new QueryEvent(input);

        if (this.#events.length >= this.#maxEvents) {
            this.emit('capacityExceeded', {
                maximum: this.#maxEvents
            });

            this.#events.shift();
        }

        this.#events.push(event);

        const fingerprint = QueryFingerprint.create(event.sql);

        if (!this.#groups.has(fingerprint)) {
            this.#groups.set(fingerprint, {
                fingerprint,
                sql: event.sql,
                events: []
            });
        }

        const group = this.#groups.get(fingerprint);
        group.events.push(event);

        if (event.durationMs >= this.#policy.slowMs) {
            this.emit('slowQuery', event);
        }

        this.emit('queryRecorded', {
            id: event.id,
            fingerprint
        });

        return fingerprint;
    }

    analyze(fingerprint) {
        const group = this.#groups.get(fingerprint);

        if (!group) {
            throw new ValidationError(
                `Unknown fingerprint: ${fingerprint}`
            );
        }

        const metrics = QueryMetrics.calculate(
            group.events,
            this.#policy
        );

        return Object.freeze({
            fingerprint,
            sql: group.sql,
            metrics,
            recommendations: RecommendationService.evaluate(
                group.sql,
                metrics
            )
        });
    }

    analyzeAll() {
        return [...this.#groups.keys()]
            .map(key => this.analyze(key))
            .sort(
                (a, b) =>
                    b.metrics.totalTimeMs -
                    a.metrics.totalTimeMs
            );
    }

    topSlowQueries(limit = 10) {
        if (!Number.isInteger(limit) || limit < 1) {
            throw new ValidationError('Limit must be positive');
        }

        return this.#events
            .filter(e => e.durationMs >= this.#policy.slowMs)
            .slice()
            .sort((a, b) => b.durationMs - a.durationMs)
            .slice(0, limit);
    }

    get eventCount() {
        return this.#events.length;
    }
}

class AsyncQueryExecutor {
    constructor(monitor, concurrency = 5) {
        if (!Number.isInteger(concurrency) || concurrency < 1) {
            throw new ValidationError(
                'Concurrency must be a positive integer'
            );
        }

        this.monitor = monitor;
        this.concurrency = concurrency;
        this.active = 0;
        this.queue = [];
    }

    execute(id, sql, operation) {
        if (typeof operation !== 'function') {
            return Promise.reject(
                new ValidationError('Operation must be a function')
            );
        }

        return new Promise((resolve, reject) => {
            this.queue.push({
                id,
                sql,
                operation,
                resolve,
                reject
            });

            this.#drain();
        });
    }

    #drain() {
        while (
            this.active < this.concurrency &&
            this.queue.length > 0
        ) {
            const task = this.queue.shift();
            this.active++;

            this.#run(task)
                .finally(() => {
                    this.active--;
                    this.#drain();
                });
        }
    }

    async #run(task) {
        const start = process.hrtime.bigint();
        let error = null;

        try {
            const result = await task.operation();

            task.resolve(result);
        } catch (exception) {
            error = exception.message;
            task.reject(exception);
        } finally {
            const durationMs = Number(
                process.hrtime.bigint() - start
            ) / 1_000_000;

            this.monitor.record({
                id: task.id,
                sql: task.sql,
                durationMs,
                error,
                rowsReturned: 0
            });
        }
    }
}

async function saveReport(monitor, filename) {
    const report = {
        generatedAt: new Date().toISOString(),
        eventCount: monitor.eventCount,
        queries: monitor.analyzeAll()
    };

    await fs.writeFile(
        filename,
        JSON.stringify(report, null, 2),
        {
            encoding: 'utf8',
            mode: 0o600
        }
    );
}

async function main() {
    const monitor = new QueryMonitor(
        new QueryPolicy({
            slowMs: 500,
            criticalMs: 2000,
            frequencyLimit: 100,
            totalTimeLimitMs: 10000
        })
    );

    monitor.on('slowQuery', event => {
        console.warn(
            `[SLOW QUERY] ${event.id}: ${event.durationMs.toFixed(2)} ms`
        );
    });

    monitor.on('capacityExceeded', event => {
        console.warn(
            `Telemetry capacity reached: ${event.maximum}`
        );
    });

    const executor = new AsyncQueryExecutor(monitor, 3);

    const operations = [
        {
            id: 'Q001',
            sql: 'SELECT * FROM orders WHERE customer_id = 10',
            duration: 650
        },
        {
            id: 'Q002',
            sql: 'SELECT * FROM orders WHERE customer_id = 20',
            duration: 240
        },
        {
            id: 'Q003',
            sql: 'SELECT SUM(amount) FROM orders GROUP BY status',
            duration: 2100
        },
        {
            id: 'Q004',
            sql: 'SELECT * FROM orders WHERE customer_id = 30',
            duration: 120
        },
        {
            id: 'Q005',
            sql: 'SELECT SUM(amount) FROM orders GROUP BY status',
            duration: 1700
        }
    ];

    await Promise.all(
        operations.map(item =>
            executor.execute(
                item.id,
                item.sql,
                async () => {
                    await new Promise(resolve =>
                        setTimeout(resolve, item.duration)
                    );

                    return {
                        completed: true,
                        queryId: item.id
                    };
                }
            )
        )
    );

    console.log('\nQUERY PERFORMANCE ANALYSIS');

    for (const result of monitor.analyzeAll()) {
        console.log('\nFingerprint:', result.fingerprint);
        console.log('SQL:', result.sql);
        console.log('Metrics:', result.metrics);
        console.log('Recommendations:');

        for (const recommendation of result.recommendations) {
            console.log('-', recommendation);
        }
    }

    await saveReport(
        monitor,
        'query_performance_report.json'
    );

    console.log('\nReport written successfully.');
}

if (require.main === module) {
    main().catch(error => {
        console.error('Performance monitoring failed:', error);
        process.exitCode = 1;
    });
}

module.exports = {
    QueryEvent,
    QueryPolicy,
    QueryFingerprint,
    QueryMetrics,
    QueryMonitor,
    RecommendationService,
    AsyncQueryExecutor
};
