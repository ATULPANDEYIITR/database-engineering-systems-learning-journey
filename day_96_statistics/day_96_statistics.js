'use strict';

/**
 * Statistics-driven query planning laboratory.
 *
 * Demonstrates:
 * - Frequency distributions and histograms
 * - Distinct-value estimation
 * - Selectivity and cardinality
 * - Join estimation
 * - Statistics freshness
 * - Event-driven ANALYZE simulation
 * - Cost-based access-path selection
 *
 * Runtime: Node.js 18+
 * Dependencies: None
 */

const { EventEmitter } = require('node:events');
const { performance } = require('node:perf_hooks');

class ValidationError extends Error {
    constructor(message) {
        super(message);
        this.name = 'ValidationError';
    }
}

function validateNumber(value, name, minimum = 0) {
    if (!Number.isFinite(value) || value < minimum) {
        throw new ValidationError(`${name} must be finite and >= ${minimum}`);
    }
}

function quantile(sorted, probability) {
    if (sorted.length === 0) return null;

    const index = Math.min(
        sorted.length - 1,
        Math.floor(probability * sorted.length)
    );

    return sorted[index];
}

class ColumnProfile {
    constructor(name, values, options = {}) {
        if (!name || typeof name !== 'string') {
            throw new ValidationError('Column name is required.');
        }

        const {
            bucketCount = 6,
            mcvLimit = 3
        } = options;

        if (!Number.isInteger(bucketCount) || bucketCount <= 0) {
            throw new ValidationError('Invalid bucket count.');
        }

        if (!Number.isInteger(mcvLimit) || mcvLimit < 0) {
            throw new ValidationError('Invalid MCV limit.');
        }

        if (!Array.isArray(values)) {
            throw new ValidationError('Values must be an array.');
        }

        this.name = name;
        this.rowCount = values.length;
        this.nullCount = values.filter(v => v === null).length;

        const valid = values
            .filter(v => v !== null && v !== undefined)
            .map(v => {
                validateNumber(v, 'Column value', -Infinity);
                return v;
            })
            .sort((a, b) => a - b);

        this.nonNullCount = valid.length;
        this.distinctCount = new Set(valid).size;
        this.minimum = valid.length ? valid[0] : null;
        this.maximum = valid.length ? valid[valid.length - 1] : null;

        const frequency = new Map();

        for (const value of valid) {
            frequency.set(value, (frequency.get(value) || 0) + 1);
        }

        this.mostCommonValues = new Map(
            [...frequency.entries()]
                .sort((a, b) => b[1] - a[1])
                .slice(0, mcvLimit)
        );

        this.histogram = this.buildHistogram(valid, bucketCount);
        this.analyzedAt = new Date();
        this.validate();
    }

    buildHistogram(values, bucketCount) {
        const buckets = [];

        if (values.length === 0) return buckets;

        for (let i = 0; i < bucketCount; i++) {
            const start = Math.floor(i * values.length / bucketCount);
            const end = Math.floor((i + 1) * values.length / bucketCount);

            if (start === end) continue;

            const segment = values.slice(start, end);

            buckets.push(Object.freeze({
                lower: segment[0],
                upper: segment[segment.length - 1],
                frequency: segment.length
            }));
        }

        return buckets;
    }

    validate() {
        const total = this.histogram.reduce(
            (sum, bucket) => sum + bucket.frequency,
            0
        );

        if (total !== this.nonNullCount) {
            throw new ValidationError('Histogram count mismatch.');
        }

        if (this.distinctCount > this.nonNullCount) {
            throw new ValidationError('Invalid distinct count.');
        }
    }

    get nullFraction() {
        return this.rowCount === 0 ? 0 : this.nullCount / this.rowCount;
    }

    estimateEquality(value) {
        if (this.rowCount === 0) return 0;

        if (this.mostCommonValues.has(value)) {
            return this.mostCommonValues.get(value);
        }

        const remainingRows = this.nonNullCount -
            [...this.mostCommonValues.values()].reduce((a, b) => a + b, 0);

        const remainingDistinct = Math.max(
            1,
            this.distinctCount - this.mostCommonValues.size
        );

        return Math.min(
            this.rowCount,
            remainingRows / remainingDistinct
        );
    }

    estimateRange(lower, upper) {
        if (lower !== null && upper !== null && lower > upper) {
            throw new ValidationError('Invalid range boundaries.');
        }

        if (this.rowCount === 0) return 0;

        let estimated = 0;

        for (const bucket of this.histogram) {
            if (lower !== null && bucket.upper < lower) continue;
            if (upper !== null && bucket.lower > upper) continue;

            if (bucket.lower === bucket.upper) {
                estimated += bucket.frequency;
                continue;
            }

            const lo = lower === null
                ? bucket.lower
                : Math.max(bucket.lower, lower);

            const hi = upper === null
                ? bucket.upper
                : Math.min(bucket.upper, upper);

            const fraction = Math.max(
                0,
                Math.min(
                    1,
                    (hi - lo) / (bucket.upper - bucket.lower)
                )
            );

            estimated += fraction * bucket.frequency;
        }

        return Math.min(1, estimated / this.rowCount);
    }
}

class RelationStatistics {
    constructor(name, rowCount, columns) {
        if (!name || !Number.isInteger(rowCount) || rowCount < 0) {
            throw new ValidationError('Invalid relation definition.');
        }

        this.name = name;
        this.rowCount = rowCount;
        this.columns = new Map(Object.entries(columns));

        for (const [name, profile] of this.columns) {
            if (!(profile instanceof ColumnProfile)) {
                throw new ValidationError(`Invalid profile: ${name}`);
            }

            if (profile.rowCount !== rowCount) {
                throw new ValidationError('Relation row count mismatch.');
            }
        }
    }
}

class CardinalityModel {
    static estimateJoin(leftRows, rightRows, leftNDV, rightNDV) {
        for (const [name, value] of Object.entries({
            leftRows, rightRows, leftNDV, rightNDV
        })) {
            validateNumber(value, name);
        }

        if (leftNDV === 0 || rightNDV === 0) return 0;

        return leftRows * rightRows / Math.max(leftNDV, rightNDV);
    }

    static qError(estimate, actual) {
        validateNumber(estimate, 'estimate');
        validateNumber(actual, 'actual');

        if (estimate === 0 && actual === 0) return 1;

        return Math.max(estimate, actual) /
            Math.max(1, Math.min(estimate, actual));
    }
}

class QueryPlanner {
    constructor(configuration = {}) {
        this.sequentialPageCost = configuration.sequentialPageCost ?? 1;
        this.indexLookupCost = configuration.indexLookupCost ?? 3;
        this.tupleAccessCost = configuration.tupleAccessCost ?? 4;

        for (const value of [
            this.sequentialPageCost,
            this.indexLookupCost,
            this.tupleAccessCost
        ]) {
            validateNumber(value, 'Planner cost');
        }
    }

    planEquality(relation, columnName, value, indexed = true) {
        const profile = relation.columns.get(columnName);

        if (!profile) {
            throw new ValidationError(`Unknown column ${columnName}`);
        }

        const rows = profile.estimateEquality(value);
        const sequentialCost = relation.rowCount * this.sequentialPageCost;
        const indexCost = this.indexLookupCost +
            rows * this.tupleAccessCost;

        const useIndex = indexed && indexCost < sequentialCost;

        return Object.freeze({
            relation: relation.name,
            accessPath: useIndex ? 'INDEX_SCAN' : 'SEQUENTIAL_SCAN',
            estimatedRows: rows,
            estimatedCost: useIndex ? indexCost : sequentialCost,
            alternatives: {
                sequentialCost,
                indexCost
            }
        });
    }
}

class StatisticsRepository extends EventEmitter {
    constructor(analyzeThreshold = 100) {
        super();

        if (!Number.isInteger(analyzeThreshold) || analyzeThreshold <= 0) {
            throw new ValidationError('Invalid analyze threshold.');
        }

        this.analyzeThreshold = analyzeThreshold;
        this.tables = new Map();
    }

    register(name, initialRows = 0) {
        if (this.tables.has(name)) {
            throw new ValidationError('Table already registered.');
        }

        validateNumber(initialRows, 'Initial row count');

        this.tables.set(name, {
            rows: initialRows,
            modifications: 0,
            version: 1,
            analyzedVersion: 1,
            analyzedRows: initialRows
        });

        this.emit('registered', { name, initialRows });
    }

    modify(name, count = 1) {
        const table = this.tables.get(name);

        if (!table) throw new ValidationError('Unknown table.');
        if (!Number.isInteger(count) || count <= 0) {
            throw new ValidationError('Modification count must be positive.');
        }

        table.rows += count;
        table.modifications += count;
        table.version++;

        this.emit('modified', {
            name,
            rows: table.rows,
            modifications: table.modifications
        });
    }

    needsAnalyze(name) {
        const table = this.tables.get(name);

        if (!table) throw new ValidationError('Unknown table.');

        return table.modifications >= this.analyzeThreshold;
    }

    async analyze(name, collector) {
        const table = this.tables.get(name);

        if (!table) throw new ValidationError('Unknown table.');
        if (typeof collector !== 'function') {
            throw new ValidationError('Collector must be a function.');
        }

        const versionAtStart = table.version;

        // Yield execution to model asynchronous statistics collection.
        const profile = await Promise.resolve().then(
            () => collector(table.rows)
        );

        if (table.version !== versionAtStart) {
            this.emit('analyze-conflict', { name });
            throw new Error('Table changed during analysis; retry required.');
        }

        table.analyzedVersion = versionAtStart;
        table.analyzedRows = table.rows;
        table.modifications = 0;

        this.emit('analyzed', { name, profile });

        return profile;
    }

    snapshot(name) {
        const table = this.tables.get(name);

        if (!table) throw new ValidationError('Unknown table.');

        return Object.freeze({
            ...table,
            stale: table.version !== table.analyzedVersion
        });
    }
}

async function main() {
    const randomValues = [];

    for (let i = 0; i < 500; i++) randomValues.push(1);
    for (let i = 0; i < 200; i++) randomValues.push(2);
    for (let i = 0; i < 100; i++) randomValues.push(3);
    for (let i = 0; i < 200; i++) {
        randomValues.push(4 + Math.floor(Math.random() * 30));
    }

    randomValues.push(null, null, null);

    const start = performance.now();

    const profile = new ColumnProfile(
        'customer_segment',
        randomValues,
        { bucketCount: 8, mcvLimit: 3 }
    );

    const relation = new RelationStatistics(
        'customers',
        randomValues.length,
        { customer_segment: profile }
    );

    const planner = new QueryPlanner();

    console.log('COLUMN STATISTICS');
    console.log({
        rows: profile.rowCount,
        nullFraction: profile.nullFraction,
        distinctValues: profile.distinctCount,
        minimum: profile.minimum,
        maximum: profile.maximum,
        mostCommonValues: [...profile.mostCommonValues.entries()],
        histogram: profile.histogram
    });

    console.log('\nQUERY PLAN');

    const plan = planner.planEquality(
        relation,
        'customer_segment',
        1,
        true
    );

    console.log(plan);

    const actual = randomValues.filter(v => v === 1).length;

    console.log('\nESTIMATION QUALITY');
    console.log({
        estimatedRows: plan.estimatedRows,
        actualRows: actual,
        qError: CardinalityModel.qError(plan.estimatedRows, actual)
    });

    const joinRows = CardinalityModel.estimateJoin(
        10000, 2000, 500, 100
    );

    console.log('\nJOIN ESTIMATE:', joinRows);

    console.log('\nRANGE SELECTIVITY:',
        profile.estimateRange(2, 5));

    const catalog = new StatisticsRepository(100);

    catalog.on('modified', event => {
        console.log('Modification event:', event);
    });

    catalog.on('analyzed', event => {
        console.log('ANALYZE completed:', event.name);
    });

    catalog.register('customers', 1000);
    catalog.modify('customers', 150);

    console.log('\nSTATISTICS SNAPSHOT');
    console.log(catalog.snapshot('customers'));

    if (catalog.needsAnalyze('customers')) {
        await catalog.analyze(
            'customers',
            rowCount => ({
                observedRows: rowCount,
                collectedAt: new Date().toISOString()
            })
        );
    }

    console.log('Fresh snapshot:', catalog.snapshot('customers'));

    // Edge-case verification.
    const empty = new ColumnProfile('empty', []);
    if (empty.estimateEquality(10) !== 0) {
        throw new Error('Empty-column estimation failed.');
    }

    if (empty.estimateRange(null, null) !== 0) {
        throw new Error('Empty-range estimation failed.');
    }

    try {
        profile.estimateRange(10, 2);
        throw new Error('Invalid range was accepted.');
    } catch (error) {
        if (!(error instanceof ValidationError)) throw error;
    }

    console.log('\nAll validation checks passed.');
    console.log(`Execution time: ${(performance.now() - start).toFixed(2)} ms`);
}

main().catch(error => {
    console.error('Statistics engine failure:', error.message);
    process.exitCode = 1;
});
