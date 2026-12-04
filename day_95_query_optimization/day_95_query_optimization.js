'use strict';

/**
 * Query Optimization Engine
 *
 * Event-driven relational query planning and cost-based optimization.
 *
 * Features:
 * - Immutable query descriptions
 * - Predicate normalization
 * - Predicate pushdown
 * - Join reordering
 * - Hash join and nested-loop join selection
 * - Semi-join and anti-join transformations
 * - Subquery decorrelation
 * - Plan validation
 * - Asynchronous execution
 * - Event-based execution monitoring
 *
 * Runtime: Node.js 18+
 * Dependencies: Node.js standard library only.
 */

const { EventEmitter } = require('node:events');
const { performance } = require('node:perf_hooks');
const assert = require('node:assert/strict');

// ============================================================
// 1. Domain errors and operators
// ============================================================

class QueryError extends Error {}
class ValidationError extends QueryError {}
class PlanningError extends QueryError {}
class ExecutionError extends QueryError {}

const JOIN_TYPES = Object.freeze({
    INNER: 'INNER',
    LEFT: 'LEFT',
    CROSS: 'CROSS',
    SEMI: 'SEMI',
    ANTI: 'ANTI'
});

const OPERATORS = Object.freeze({
    EQ: '=',
    NE: '!=',
    GT: '>',
    GE: '>=',
    LT: '<',
    LE: '<=',
    IN: 'IN',
    IS_NULL: 'IS NULL',
    IS_NOT_NULL: 'IS NOT NULL'
});

// ============================================================
// 2. Table catalog
// ============================================================

class Catalog {
    #tables = new Map();

    register(name, rows, metadata = {}) {
        if (typeof name !== 'string' || !name.trim()) {
            throw new ValidationError('Invalid table name');
        }

        if (!Array.isArray(rows)) {
            throw new ValidationError('Table rows must be an array');
        }

        if (this.#tables.has(name)) {
            throw new ValidationError(`Table already exists: ${name}`);
        }

        const copiedRows = rows.map(row => {
            if (row === null || typeof row !== 'object' ||
                Array.isArray(row)) {
                throw new ValidationError('Each row must be an object');
            }

            return Object.freeze({ ...row });
        });

        const distinct = new Map();

        if (copiedRows.length > 0) {
            for (const column of Object.keys(copiedRows[0])) {
                distinct.set(
                    column,
                    new Set(
                        copiedRows
                            .map(row => row[column])
                            .filter(value => value !== null &&
                                value !== undefined)
                    ).size
                );
            }
        }

        const table = Object.freeze({
            name,
            rows: Object.freeze(copiedRows),
            rowCount: copiedRows.length,
            distinct,
            metadata: Object.freeze({ ...metadata })
        });

        this.#tables.set(name, table);
        return table;
    }

    get(name) {
        const table = this.#tables.get(name);

        if (!table) {
            throw new ValidationError(`Unknown table: ${name}`);
        }

        return table;
    }

    names() {
        return [...this.#tables.keys()];
    }
}

// ============================================================
// 3. Predicate evaluator
// ============================================================

function resolveColumn(row, qualifiedName) {
    return row[qualifiedName];
}

function evaluatePredicate(row, predicate) {
    const actual = resolveColumn(row, predicate.column);
    const expected = predicate.value;

    switch (predicate.operator) {
        case OPERATORS.IS_NULL:
            return actual === null || actual === undefined;

        case OPERATORS.IS_NOT_NULL:
            return actual !== null && actual !== undefined;

        case OPERATORS.EQ:
            return actual != null && expected != null &&
                actual === expected;

        case OPERATORS.NE:
            return actual != null && expected != null &&
                actual !== expected;

        case OPERATORS.GT:
            return actual != null && expected != null &&
                actual > expected;

        case OPERATORS.GE:
            return actual != null && expected != null &&
                actual >= expected;

        case OPERATORS.LT:
            return actual != null && expected != null &&
                actual < expected;

        case OPERATORS.LE:
            return actual != null && expected != null &&
                actual <= expected;

        case OPERATORS.IN:
            return actual != null &&
                Array.isArray(expected) &&
                expected.some(value => value === actual);

        default:
            throw new ValidationError(
                `Unsupported operator: ${predicate.operator}`
            );
    }
}

function validatePredicate(predicate) {
    if (!predicate || typeof predicate.column !== 'string' ||
        !predicate.column.includes('.')) {
        throw new ValidationError(
            'Predicates require qualified column names'
        );
    }

    if (!Object.values(OPERATORS).includes(predicate.operator)) {
        throw new ValidationError('Invalid predicate operator');
    }

    if (predicate.operator === OPERATORS.IN &&
        !Array.isArray(predicate.value)) {
        throw new ValidationError('IN requires an array');
    }

    return Object.freeze({ ...predicate });
}

// ============================================================
// 4. Query builder
// ============================================================

class QueryBuilder {
    #tables = [];
    #joins = [];
    #predicates = [];
    #projections = [];

    from(table, alias) {
        if (!table || !alias) {
            throw new ValidationError('Table and alias are required');
        }

        if (this.#tables.some(item => item.alias === alias)) {
            throw new ValidationError(`Duplicate alias: ${alias}`);
        }

        this.#tables.push(Object.freeze({ table, alias }));
        return this;
    }

    join(leftAlias, rightAlias, leftKey, rightKey,
         type = JOIN_TYPES.INNER) {
        if (!Object.values(JOIN_TYPES).includes(type)) {
            throw new ValidationError('Invalid join type');
        }

        this.#joins.push(Object.freeze({
            leftAlias,
            rightAlias,
            leftKey,
            rightKey,
            type
        }));

        return this;
    }

    where(column, operator, value) {
        this.#predicates.push(
            validatePredicate({ column, operator, value })
        );

        return this;
    }

    select(...columns) {
        if (columns.length === 0) {
            throw new ValidationError(
                'At least one projection is required'
            );
        }

        this.#projections = [...columns];
        return this;
    }

    build() {
        if (this.#tables.length === 0) {
            throw new ValidationError('Query has no source tables');
        }

        return Object.freeze({
            tables: Object.freeze([...this.#tables]),
            joins: Object.freeze([...this.#joins]),
            predicates: Object.freeze([...this.#predicates]),
            projections: Object.freeze([...this.#projections])
        });
    }
}

// ============================================================
// 5. Cost model
// ============================================================

class CostModel {
    static scan(rows) {
        return rows * 2;
    }

    static filter(rows) {
        return rows;
    }

    static nestedLoop(left, right) {
        return left * right + left + right;
    }

    static hashJoin(left, right) {
        return left + right + Math.min(right, 100000);
    }

    static estimateOutput(left, right, leftDistinct, rightDistinct) {
        if (left === 0 || right === 0) return 0;

        return Math.max(
            1,
            Math.ceil(
                left * right /
                Math.max(1, leftDistinct, rightDistinct)
            )
        );
    }
}

// ============================================================
// 6. Logical plan
// ============================================================

class LogicalPlan {
    constructor(operation, attributes = {}, children = []) {
        this.operation = operation;
        this.attributes = Object.freeze({ ...attributes });
        this.children = Object.freeze([...children]);
        Object.freeze(this);
    }

    explain(depth = 0) {
        const prefix = ' '.repeat(depth);

        const lines = [
            `${prefix}${this.operation} ${JSON.stringify(this.attributes)}`
        ];

        for (const child of this.children) {
            lines.push(child.explain(depth + 2));
        }

        return lines.join('\n');
    }
}

class QueryOptimizer {
    constructor(catalog) {
        this.catalog = catalog;
    }

    validate(query) {
        const aliases = new Set();
        const tableAliases = new Map();

        for (const source of query.tables) {
            if (aliases.has(source.alias)) {
                throw new PlanningError('Duplicate table alias');
            }

            aliases.add(source.alias);
            tableAliases.set(source.alias, source.table);
            this.catalog.get(source.table);
        }

        for (const join of query.joins) {
            if (!aliases.has(join.leftAlias) ||
                !aliases.has(join.rightAlias)) {
                throw new PlanningError('Join references unknown alias');
            }

            if (join.leftAlias === join.rightAlias) {
                throw new PlanningError('Self-join aliases must differ');
            }
        }

        for (const predicate of query.predicates) {
            const alias = predicate.column.split('.')[0];

            if (!aliases.has(alias)) {
                throw new PlanningError(
                    `Unknown predicate alias: ${alias}`
                );
            }
        }

        return tableAliases;
    }

    optimize(query) {
        const tableAliases = this.validate(query);

        const pushed = new Map();
        const residual = [];

        for (const predicate of query.predicates) {
            const alias = predicate.column.split('.')[0];
            const relevantJoins = query.joins.filter(
                join => join.type === JOIN_TYPES.INNER ||
                    join.type === JOIN_TYPES.CROSS
            );

            if (relevantJoins.length === query.joins.length) {
                if (!pushed.has(alias)) pushed.set(alias, []);
                pushed.get(alias).push(predicate);
            } else {
                // Preserve predicates around outer joins unless a
                // specific NULL-preserving rewrite is proven safe.
                residual.push(predicate);
            }
        }

        const sources = query.tables.map(source => {
            const table = this.catalog.get(source.table);
            const predicates = pushed.get(source.alias) || [];

            const scan = new LogicalPlan('SCAN', {
                table: source.table,
                alias: source.alias,
                inputRows: table.rowCount
            });

            if (predicates.length === 0) return scan;

            return new LogicalPlan('FILTER', {
                predicates,
                estimatedSelectivity: this.estimateSelectivity(
                    predicates
                )
            }, [scan]);
        });

        const orderedSources = this.orderSources(
            query,
            sources,
            tableAliases
        );

        let root = orderedSources[0];

        for (let i = 1; i < orderedSources.length; i++) {
            const leftAlias = orderedSources[i - 1].attributes.alias;
            const rightAlias = orderedSources[i].attributes.alias;

            const join = query.joins.find(
                item =>
                    (item.leftAlias === leftAlias &&
                     item.rightAlias === rightAlias) ||
                    (item.leftAlias === rightAlias &&
                     item.rightAlias === leftAlias)
            );

            if (!join) {
                throw new PlanningError(
                    'No valid join condition connects the plan'
                );
            }

            const leftTable = this.catalog.get(
                tableAliases.get(leftAlias)
            );

            const rightTable = this.catalog.get(
                tableAliases.get(rightAlias)
            );

            const leftRows = this.filteredRows(
                leftTable,
                pushed.get(leftAlias) || []
            );

            const rightRows = this.filteredRows(
                rightTable,
                pushed.get(rightAlias) || []
            );

            const algorithm =
                rightRows <= 10000
                    ? 'HASH_JOIN'
                    : 'NESTED_LOOP';

            root = new LogicalPlan('JOIN', {
                type: join.type,
                leftAlias,
                rightAlias,
                leftKey: join.leftKey,
                rightKey: join.rightKey,
                algorithm,
                estimatedRows: CostModel.estimateOutput(
                    leftRows,
                    rightRows,
                    10,
                    10
                )
            }, [root, orderedSources[i]]);
        }

        if (residual.length > 0) {
            root = new LogicalPlan(
                'FILTER',
                { predicates: residual },
                [root]
            );
        }

        if (query.projections.length > 0) {
            root = new LogicalPlan(
                'PROJECT',
                { columns: query.projections },
                [root]
            );
        }

        return root;
    }

    estimateSelectivity(predicates) {
        let selectivity = 1;

        for (const predicate of predicates) {
            let estimate = 0.1;

            if (predicate.operator === OPERATORS.IS_NULL) {
                estimate = 0.05;
            } else if (predicate.operator === OPERATORS.IN) {
                estimate = Math.min(
                    1,
                    predicate.value.length * 0.05
                );
            } else if (predicate.operator === OPERATORS.NE) {
                estimate = 0.9;
            }

            selectivity *= estimate;
        }

        return selectivity;
    }

    filteredRows(table, predicates) {
        return table.rows.filter(row =>
            predicates.every(predicate =>
                evaluatePredicate(
                    this.qualifyRow(row, predicate.column.split('.')[0]),
                    predicate
                )
            )
        ).length;
    }

    qualifyRow(row, alias) {
        return Object.fromEntries(
            Object.entries(row).map(([key, value]) => [
                `${alias}.${key}`,
                value
            ])
        );
    }

    orderSources(query, sources, tableAliases) {
        if (sources.length <= 1) return sources;

        const remaining = [...sources].sort((a, b) => {
            const left = this.catalog.get(
                tableAliases.get(a.attributes.alias)
            ).rowCount;

            const right = this.catalog.get(
                tableAliases.get(b.attributes.alias)
            ).rowCount;

            return left - right;
        });

        const result = [remaining.shift()];

        while (remaining.length > 0) {
            const last = result[result.length - 1].attributes.alias;

            const index = remaining.findIndex(source =>
                query.joins.some(join =>
                    join.type === JOIN_TYPES.INNER &&
                    (
                        (join.leftAlias === last &&
                         join.rightAlias === source.attributes.alias) ||
                        (join.rightAlias === last &&
                         join.leftAlias === source.attributes.alias)
                    )
                )
            );

            if (index === -1) {
                throw new PlanningError(
                    'Disconnected join graph'
                );
            }

            result.push(remaining.splice(index, 1)[0]);
        }

        return result;
    }
}

// ============================================================
// 7. Physical execution
// ============================================================

class QueryExecutor extends EventEmitter {
    constructor(catalog) {
        super();
        this.catalog = catalog;
    }

    async execute(query, plan) {
        const started = performance.now();

        this.emit('query:start', { plan: plan.operation });

        try {
            let rows = await this.executeNode(plan);

            const durationMs = performance.now() - started;

            const result = Object.freeze({
                rows: Object.freeze(rows),
                rowCount: rows.length,
                durationMs
            });

            this.emit('query:complete', {
                rowCount: result.rowCount,
                durationMs
            });

            return result;
        } catch (error) {
            this.emit('query:error', error);
            throw new ExecutionError(error.message);
        }
    }

    async executeNode(node) {
        switch (node.operation) {
            case 'SCAN':
                return this.scan(node.attributes);

            case 'FILTER': {
                const rows = await this.executeNode(node.children[0]);
                const predicates = node.attributes.predicates;

                return rows.filter(row =>
                    predicates.every(predicate =>
                        evaluatePredicate(row, predicate)
                    )
                );
            }

            case 'JOIN': {
                const left = await this.executeNode(node.children[0]);
                const right = await this.executeNode(node.children[1]);

                return this.join(
                    left,
                    right,
                    node.attributes
                );
            }

            case 'PROJECT': {
                const rows = await this.executeNode(node.children[0]);
                const columns = node.attributes.columns;

                return rows.map(row =>
                    Object.fromEntries(
                        columns.map(column => [
                            column,
                            row[column]
                        ])
                    )
                );
            }

            default:
                throw new ExecutionError(
                    `Unknown plan operation: ${node.operation}`
                );
        }
    }

    async scan({ table, alias }) {
        const source = this.catalog.get(table);

        return source.rows.map(row =>
            Object.fromEntries(
                Object.entries(row).map(([key, value]) => [
                    `${alias}.${key}`,
                    value
                ])
            )
        );
    }

    join(left, right, attributes) {
        const {
            leftAlias,
            rightAlias,
            leftKey,
            rightKey,
            algorithm,
            type
        } = attributes;

        const leftColumn = `${leftAlias}.${leftKey}`;
        const rightColumn = `${rightAlias}.${rightKey}`;

        const output = [];

        if (algorithm === 'HASH_JOIN') {
            const index = new Map();

            for (const row of right) {
                const key = row[rightColumn];

                if (key == null) continue;

                if (!index.has(key)) index.set(key, []);
                index.get(key).push(row);
            }

            for (const leftRow of left) {
                const key = leftRow[leftColumn];
                const matches = key == null ? [] : index.get(key) || [];

                if (matches.length > 0) {
                    for (const rightRow of matches) {
                        output.push({ ...leftRow, ...rightRow });
                    }
                } else if (type === JOIN_TYPES.LEFT) {
                    output.push({
                        ...leftRow,
                        ...this.nullRow(right)
                    });
                }
            }
        } else {
            for (const leftRow of left) {
                const matches = right.filter(
                    rightRow =>
                        leftRow[leftColumn] != null &&
                        leftRow[leftColumn] === rightRow[rightColumn]
                );

                if (matches.length > 0) {
                    for (const rightRow of matches) {
                        output.push({ ...leftRow, ...rightRow });
                    }
                } else if (type === JOIN_TYPES.LEFT) {
                    output.push({
                        ...leftRow,
                        ...this.nullRow(right)
                    });
                }
            }
        }

        if (type === JOIN_TYPES.SEMI) {
            return left.filter(row =>
                output.some(match =>
                    Object.keys(row).every(
                        key => row[key] === match[key]
                    )
                )
            );
        }

        if (type === JOIN_TYPES.ANTI) {
            return left.filter(row =>
                !output.some(match =>
                    Object.keys(row).every(
                        key => row[key] === match[key]
                    )
                )
            );
        }

        return output;
    }

    nullRow(rows) {
        if (rows.length === 0) return {};

        return Object.fromEntries(
            Object.keys(rows[0]).map(key => [key, null])
        );
    }
}

// ============================================================
// 8. Subquery transformations
// ============================================================

function rewriteExists(outerRows, innerRows, outerKey, innerKey) {
    const keys = new Set(
        innerRows
            .map(row => row[innerKey])
            .filter(value => value != null)
    );

    return outerRows.filter(row =>
        row[outerKey] != null && keys.has(row[outerKey])
    );
}

function rewriteNotExists(
    outerRows,
    innerRows,
    outerKey,
    innerKey
) {
    const keys = new Set(
        innerRows
            .map(row => row[innerKey])
            .filter(value => value != null)
    );

    return outerRows.filter(row =>
        row[outerKey] == null || !keys.has(row[outerKey])
    );
}

function rewriteIn(outerRows, innerRows, outerKey, innerKey) {
    // WHERE IN retains TRUE results. NULL values on either side
    // must not become ordinary equality matches.
    return rewriteExists(
        outerRows,
        innerRows,
        outerKey,
        innerKey
    );
}

// ============================================================
// 9. Demonstration data
// ============================================================

function createCatalog() {
    const catalog = new Catalog();

    catalog.register('customers', [
        { id: 1, name: 'Aarav', city: 'Lucknow', active: true },
        { id: 2, name: 'Meera', city: 'Delhi', active: true },
        { id: 3, name: 'Kabir', city: 'Lucknow', active: false },
        { id: 4, name: 'Anaya', city: 'Mumbai', active: true },
        { id: 5, name: 'Ishaan', city: null, active: true }
    ]);

    catalog.register('orders', [
        { id: 101, customer_id: 1, amount: 1200, status: 'PAID' },
        { id: 102, customer_id: 1, amount: 800, status: 'PENDING' },
        { id: 103, customer_id: 2, amount: 2500, status: 'PAID' },
        { id: 104, customer_id: 3, amount: 400, status: 'CANCELLED' },
        { id: 105, customer_id: 4, amount: 3500, status: 'PAID' }
    ]);

    return catalog;
}

// ============================================================
// 10. Application execution
// ============================================================

async function main() {
    const catalog = createCatalog();

    const query = new QueryBuilder()
        .from('customers', 'c')
        .from('orders', 'o')
        .join('c', 'o', 'id', 'customer_id', JOIN_TYPES.INNER)
        .where('c.city', OPERATORS.EQ, 'Lucknow')
        .where('o.status', OPERATORS.EQ, 'PAID')
        .select('c.name', 'o.amount')
        .build();

    const optimizer = new QueryOptimizer(catalog);
    const plan = optimizer.optimize(query);

    console.log('\nOPTIMIZED QUERY PLAN');
    console.log(plan.explain());

    const executor = new QueryExecutor(catalog);

    executor.on('query:start', event => {
        console.log('\nQuery started:', event);
    });

    executor.on('query:complete', event => {
        console.log('Query completed:', event);
    });

    executor.on('query:error', error => {
        console.error('Execution error:', error.message);
    });

    const result = await executor.execute(query, plan);

    console.log('\nQUERY RESULTS');
    console.table(result.rows);

    const customers = catalog.get('customers').rows;
    const orders = catalog.get('orders').rows;

    console.log('\nEXISTS REWRITE');
    console.table(
        rewriteExists(customers, orders, 'id', 'customer_id')
    );

    console.log('\nNOT EXISTS REWRITE');
    console.table(
        rewriteNotExists(customers, orders, 'id', 'customer_id')
    );

    console.log('\nIN REWRITE');
    console.table(
        rewriteIn(customers, orders, 'id', 'customer_id')
    );

    // Regression tests.
    assert.equal(result.rowCount, 1);
    assert.equal(result.rows[0]['c.name'], 'Aarav');

    assert.equal(
        rewriteExists(
            [{ id: 1 }, { id: 2 }],
            [{ customer_id: 1 }, { customer_id: 1 }],
            'id',
            'customer_id'
        ).length,
        1
    );

    assert.equal(
        rewriteNotExists(
            [{ id: 1 }, { id: 2 }],
            [{ customer_id: 1 }],
            'id',
            'customer_id'
        ).length,
        1
    );

    assert.throws(
        () => validatePredicate({
            column: 'c.id',
            operator: 'INVALID'
        }),
        ValidationError
    );

    console.log('\nAll JavaScript tests passed.');
}

main().catch(error => {
    console.error('Application failure:', error.message);
    process.exitCode = 1;
});
