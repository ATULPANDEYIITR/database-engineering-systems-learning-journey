'use strict';

/**
 * Index Optimization Engine
 * Selectivity, Composite Indexes and Covering Indexes
 *
 * Runtime: Node.js 18+
 * Dependencies: Node.js standard library only.
 *
 * Provides an event-driven index recommendation engine,
 * workload analysis, and index policy validation.
 */

const EventEmitter = require('node:events');
const crypto = require('node:crypto');

// ============================================================
// 1. DOMAIN CONSTANTS
// ============================================================

const PredicateType = Object.freeze({
    EQUALITY: 'EQUALITY',
    RANGE: 'RANGE'
});

const IndexType = Object.freeze({
    BTREE: 'BTREE',
    HASH: 'HASH'
});

const IndexState = Object.freeze({
    ACTIVE: 'ACTIVE',
    INVALID: 'INVALID',
    DISABLED: 'DISABLED'
});

// ============================================================
// 2. VALIDATION
// ============================================================

class ValidationError extends Error {
    constructor(message) {
        super(message);
        this.name = 'ValidationError';
    }
}

function validateIdentifier(value, label) {
    if (
        typeof value !== 'string' ||
        !/^[a-zA-Z_][a-zA-Z0-9_]*$/.test(value)
    ) {
        throw new ValidationError(`Invalid ${label}: ${value}`);
    }
}

function validateColumns(columns, label) {
    if (!Array.isArray(columns) || columns.length === 0) {
        throw new ValidationError(`${label} cannot be empty.`);
    }

    if (new Set(columns).size !== columns.length) {
        throw new ValidationError(`${label} contains duplicates.`);
    }

    columns.forEach(column =>
        validateIdentifier(column, 'column')
    );
}

// ============================================================
// 3. COLUMN STATISTICS
// ============================================================

class ColumnStatistics {
    constructor({
        name,
        distinctValues,
        nullFraction = 0,
        histogram = null
    }) {
        validateIdentifier(name, 'column name');

        if (
            !Number.isInteger(distinctValues) ||
            distinctValues < 1
        ) {
            throw new ValidationError(
                'distinctValues must be a positive integer.'
            );
        }

        if (nullFraction < 0 || nullFraction > 1) {
            throw new ValidationError('Invalid null fraction.');
        }

        this.name = name;
        this.distinctValues = distinctValues;
        this.nullFraction = nullFraction;
        this.histogram = histogram;
    }

    equalitySelectivity() {
        return (1 - this.nullFraction) /
            this.distinctValues;
    }

    rangeSelectivity(fraction) {
        if (!(fraction > 0 && fraction <= 1)) {
            throw new ValidationError(
                'Range fraction must be in (0, 1].'
            );
        }

        return fraction;
    }
}

// ============================================================
// 4. INDEX MODEL
// ============================================================

class IndexDefinition {
    constructor({
        name,
        keys,
        included = [],
        type = IndexType.BTREE,
        state = IndexState.ACTIVE,
        unique = false
    }) {
        validateIdentifier(name, 'index name');
        validateColumns(keys, 'index keys');

        if (!Array.isArray(included)) {
            throw new ValidationError(
                'Included columns must be an array.'
            );
        }

        included.forEach(column =>
            validateIdentifier(column, 'included column')
        );

        if (
            included.some(column => keys.includes(column)) ||
            new Set(included).size !== included.length
        ) {
            throw new ValidationError(
                'Invalid included columns.'
            );
        }

        if (!Object.values(IndexType).includes(type)) {
            throw new ValidationError('Unsupported index type.');
        }

        this.name = name;
        this.keys = Object.freeze([...keys]);
        this.included = Object.freeze([...included]);
        this.type = type;
        this.state = state;
        this.unique = unique;
        this.id = crypto.randomUUID();
    }

    availableColumns() {
        return new Set([
            ...this.keys,
            ...this.included
        ]);
    }

    isCovering(projection) {
        const available = this.availableColumns();

        return projection.every(
            column => available.has(column)
        );
    }
}

// ============================================================
// 5. QUERY MODEL
// ============================================================

class QueryRequest {
    constructor({
        id,
        predicates,
        projection,
        orderBy = [],
        frequency = 1
    }) {
        if (!id || typeof id !== 'string') {
            throw new ValidationError('Query ID is required.');
        }

        if (!Array.isArray(predicates)) {
            throw new ValidationError(
                'Predicates must be an array.'
            );
        }

        if (!Array.isArray(projection)) {
            throw new ValidationError(
                'Projection must be an array.'
            );
        }

        if (!Number.isInteger(frequency) || frequency < 1) {
            throw new ValidationError(
                'Frequency must be positive.'
            );
        }

        this.id = id;
        this.predicates = predicates.map(predicate => {
            if (
                !Object.values(PredicateType).includes(
                    predicate.type
                )
            ) {
                throw new ValidationError(
                    'Invalid predicate type.'
                );
            }

            validateIdentifier(predicate.column, 'column');

            return Object.freeze({ ...predicate });
        });

        this.projection = [...new Set(projection)];
        this.orderBy = [...orderBy];
        this.frequency = frequency;
    }
}

// ============================================================
// 6. SELECTIVITY ENGINE
// ============================================================

class SelectivityEngine {
    constructor(statistics) {
        this.statistics = statistics;
    }

    estimate(query) {
        let selectivity = 1;

        for (const predicate of query.predicates) {
            const stats = this.statistics.get(
                predicate.column
            );

            if (!stats) {
                throw new ValidationError(
                    `Missing statistics for ${predicate.column}`
                );
            }

            if (predicate.type === PredicateType.EQUALITY) {
                selectivity *= stats.equalitySelectivity();
            } else {
                selectivity *= stats.rangeSelectivity(
                    predicate.fraction ?? 0.10
                );
            }
        }

        return Math.min(1, Math.max(0, selectivity));
    }
}

// ============================================================
// 7. INDEX CANDIDATE EVALUATOR
// ============================================================

class IndexEvaluator {
    constructor({
        rowCount,
        statistics
    }) {
        if (!Number.isSafeInteger(rowCount) || rowCount < 1) {
            throw new ValidationError('Invalid row count.');
        }

        this.rowCount = rowCount;
        this.statistics = statistics;
        this.selectivityEngine = new SelectivityEngine(
            statistics
        );
    }

    validateQuery(query) {
        for (const predicate of query.predicates) {
            if (!this.statistics.has(predicate.column)) {
                throw new ValidationError(
                    `Unknown predicate column: ${predicate.column}`
                );
            }
        }

        for (const column of [
            ...query.projection,
            ...query.orderBy
        ]) {
            if (!this.statistics.has(column)) {
                throw new ValidationError(
                    `Unknown query column: ${column}`
                );
            }
        }
    }

    evaluate(query, index) {
        this.validateQuery(query);

        if (index.state !== IndexState.ACTIVE) {
            return {
                index: index.name,
                usable: false,
                reason: 'Index is not active.'
            };
        }

        const predicateMap = new Map(
            query.predicates.map(
                predicate => [predicate.column, predicate]
            )
        );

        let matchedKeys = 0;
        let selectivity = 1;

        for (const column of index.keys) {
            const predicate = predicateMap.get(column);

            if (!predicate) break;

            const stats = this.statistics.get(column);

            if (predicate.type === PredicateType.EQUALITY) {
                selectivity *= stats.equalitySelectivity();
            } else {
                selectivity *= stats.rangeSelectivity(
                    predicate.fraction ?? 0.10
                );
            }

            matchedKeys++;

            if (predicate.type === PredicateType.RANGE) {
                break;
            }
        }

        if (matchedKeys === 0) {
            return {
                index: index.name,
                usable: false,
                reason: 'Leftmost index key is not constrained.'
            };
        }

        const estimatedRows = this.rowCount * selectivity;

        const covering = index.isCovering(
            query.projection
        );

        const scanCost = this.rowCount;

        let indexCost =
            Math.log2(this.rowCount + 1) +
            estimatedRows * (covering ? 0.15 : 1.0);

        if (!covering) {
            indexCost += estimatedRows * 0.25;
        }

        const orderCovered =
            query.orderBy.length === 0 ||
            query.orderBy.every(
                (column, position) =>
                    index.keys[matchedKeys + position] === column
            );

        if (query.orderBy.length > 0 && !orderCovered) {
            indexCost += estimatedRows * Math.log2(
                Math.max(2, estimatedRows)
            );
        }

        const score = Math.max(
            0,
            Math.min(
                100,
                (1 - indexCost / scanCost) * 100
            )
        );

        return {
            index: index.name,
            usable: true,
            matchedKeys,
            selectivity,
            estimatedRows,
            covering,
            orderCovered,
            indexCost,
            scanCost,
            score
        };
    }
}

// ============================================================
// 8. EVENT-DRIVEN OPTIMIZATION SERVICE
// ============================================================

class IndexOptimizationService extends EventEmitter {
    constructor({
        rowCount,
        statistics,
        indexes = []
    }) {
        super();

        this.statistics = statistics;
        this.indexes = new Map();
        this.evaluator = new IndexEvaluator({
            rowCount,
            statistics
        });

        for (const index of indexes) {
            this.registerIndex(index);
        }
    }

    registerIndex(index) {
        if (this.indexes.has(index.name)) {
            throw new ValidationError(
                `Duplicate index: ${index.name}`
            );
        }

        for (const column of [
            ...index.keys,
            ...index.included
        ]) {
            if (!this.statistics.has(column)) {
                throw new ValidationError(
                    `Unknown indexed column: ${column}`
                );
            }
        }

        this.indexes.set(index.name, index);

        this.emit('index:registered', {
            name: index.name,
            timestamp: new Date().toISOString()
        });
    }

    async optimize(query) {
        // Asynchronous boundary allows workload processing
        // to be integrated with external query telemetry.
        await Promise.resolve();

        const results = [...this.indexes.values()]
            .map(index =>
                this.evaluator.evaluate(query, index)
            )
            .filter(result => result.usable)
            .sort((a, b) => b.score - a.score);

        const recommendation = results[0] ?? null;

        const report = Object.freeze({
            queryId: query.id,
            selectivity: this.evaluator.selectivityEngine
                .estimate(query),
            candidates: results,
            recommendation
        });

        this.emit('optimization:completed', report);

        return report;
    }

    async optimizeWorkload(queries) {
        const reports = await Promise.all(
            queries.map(query => this.optimize(query))
        );

        const usage = new Map();

        for (const report of reports) {
            if (!report.recommendation) continue;

            const name = report.recommendation.index;

            usage.set(
                name,
                (usage.get(name) ?? 0) + 1
            );
        }

        return {
            reports,
            indexUsage: Object.fromEntries(usage)
        };
    }
}

// ============================================================
// 9. INDEX DESIGN POLICY
// ============================================================

function suggestCompositeIndex(query) {
    const equality = [];
    const ranges = [];

    for (const predicate of query.predicates) {
        if (predicate.type === PredicateType.EQUALITY) {
            equality.push(predicate.column);
        } else {
            ranges.push(predicate.column);
        }
    }

    const keys = [...new Set([
        ...equality,
        ...ranges
    ])];

    if (keys.length === 0) {
        throw new ValidationError(
            'Cannot suggest an index without predicates.'
        );
    }

    const included = query.projection.filter(
        column => !keys.includes(column)
    );

    return new IndexDefinition({
        name: `idx_suggested_${query.id.toLowerCase()}`,
        keys,
        included
    });
}

// ============================================================
// 10. EXECUTABLE SCENARIO
// ============================================================

async function main() {
    const statistics = new Map([
        ['order_id', new ColumnStatistics({
            name: 'order_id',
            distinctValues: 1000000
        })],
        ['tenant_id', new ColumnStatistics({
            name: 'tenant_id',
            distinctValues: 500
        })],
        ['customer_id', new ColumnStatistics({
            name: 'customer_id',
            distinctValues: 100000
        })],
        ['status', new ColumnStatistics({
            name: 'status',
            distinctValues: 5
        })],
        ['created_at', new ColumnStatistics({
            name: 'created_at',
            distinctValues: 3650
        })],
        ['total_amount', new ColumnStatistics({
            name: 'total_amount',
            distinctValues: 50000
        })]
    ]);

    const service = new IndexOptimizationService({
        rowCount: 1000000,
        statistics,
        indexes: [
            new IndexDefinition({
                name: 'idx_orders_tenant_status_date',
                keys: [
                    'tenant_id',
                    'status',
                    'created_at'
                ],
                included: [
                    'customer_id',
                    'total_amount'
                ]
            }),
            new IndexDefinition({
                name: 'idx_orders_customer',
                keys: ['customer_id']
            }),
            new IndexDefinition({
                name: 'idx_orders_status',
                keys: ['status']
            })
        ]
    });

    service.on('optimization:completed', report => {
        console.log(
            `[EVENT] Query ${report.queryId} optimized.`
        );
    });

    service.on('index:registered', event => {
        console.log(
            `[EVENT] Registered ${event.name}`
        );
    });

    const queries = [
        new QueryRequest({
            id: 'Q1',
            predicates: [
                {
                    column: 'tenant_id',
                    type: PredicateType.EQUALITY
                },
                {
                    column: 'status',
                    type: PredicateType.EQUALITY
                },
                {
                    column: 'created_at',
                    type: PredicateType.RANGE,
                    fraction: 0.05
                }
            ],
            projection: [
                'customer_id',
                'total_amount',
                'created_at'
            ],
            orderBy: ['created_at'],
            frequency: 500
        }),

        new QueryRequest({
            id: 'Q2',
            predicates: [
                {
                    column: 'customer_id',
                    type: PredicateType.EQUALITY
                }
            ],
            projection: ['order_id', 'total_amount'],
            frequency: 100
        })
    ];

    const result = await service.optimizeWorkload(
        queries
    );

    console.log('\nQUERY OPTIMIZATION');

    for (const report of result.reports) {
        console.log({
            query: report.queryId,
            selectivity: report.selectivity,
            recommendation: report.recommendation?.index ?? 'TABLE SCAN',
            covering: report.recommendation?.covering ?? false
        });
    }

    console.log('\nINDEX USAGE');
    console.log(result.indexUsage);

    const suggestion = suggestCompositeIndex(queries[0]);

    console.log('\nSUGGESTED COMPOSITE INDEX');
    console.log({
        name: suggestion.name,
        keys: suggestion.keys,
        included: suggestion.included
    });

    // Failure handling: reject duplicate indexes.
    try {
        service.registerIndex(
            new IndexDefinition({
                name: 'idx_orders_customer',
                keys: ['customer_id']
            })
        );
    } catch (error) {
        if (!(error instanceof ValidationError)) {
            throw error;
        }

        console.log('\nExpected validation:', error.message);
    }

    // Validate selectivity boundaries.
    const emptyQuery = new QueryRequest({
        id: 'Q3',
        predicates: [],
        projection: ['order_id']
    });

    const emptyReport = await service.optimize(emptyQuery);

    if (emptyReport.selectivity !== 1) {
        throw new Error('Empty predicate selectivity is invalid.');
    }

    console.log('\nAll checks completed successfully.');
}

main().catch(error => {
    console.error('Optimization failed:', error.message);
    process.exitCode = 1;
});
