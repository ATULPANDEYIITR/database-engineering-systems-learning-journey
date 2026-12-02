'use strict';

/*
 * EXPLAIN ANALYZE: Measuring Actual Query Execution
 *
 * Node.js 18+
 * Standard library only.
 *
 * Implements an event-driven PostgreSQL execution-plan analyzer,
 * plan validation, cardinality diagnostics, and benchmark comparisons.
 */

const { EventEmitter } = require('node:events');
const fs = require('node:fs/promises');

class PlanValidationError extends Error {
    constructor(message) {
        super(message);
        this.name = 'PlanValidationError';
    }
}

class QueryExecutionPlan {
    constructor(document) {
        this.document = document;
        this.root = document?.Plan;
        this.executionTime = document?.['Execution Time'];
        this.planningTime = document?.['Planning Time'];

        this.validate();
    }

    validate() {
        if (!this.document || typeof this.document !== 'object') {
            throw new PlanValidationError('Plan must be an object.');
        }

        if (!this.root || typeof this.root !== 'object') {
            throw new PlanValidationError('Root execution node is missing.');
        }

        if (!Number.isFinite(this.executionTime) || this.executionTime < 0) {
            throw new PlanValidationError('Invalid execution time.');
        }

        if (!Number.isFinite(this.planningTime) || this.planningTime < 0) {
            throw new PlanValidationError('Invalid planning time.');
        }

        this.validateNode(this.root);
    }

    validateNode(node) {
        if (!node || typeof node !== 'object') {
            throw new PlanValidationError('Invalid execution-plan node.');
        }

        const numericFields = [
            'Startup Cost',
            'Total Cost',
            'Plan Rows',
            'Actual Startup Time',
            'Actual Total Time',
            'Actual Rows',
            'Actual Loops'
        ];

        for (const field of numericFields) {
            if (!Number.isFinite(node[field]) || node[field] < 0) {
                throw new PlanValidationError(
                    `Invalid or missing node field: ${field}`
                );
            }
        }

        if (typeof node['Node Type'] !== 'string') {
            throw new PlanValidationError('Node Type is required.');
        }

        const children = node.Plans ?? [];

        if (!Array.isArray(children)) {
            throw new PlanValidationError('Plans must be an array.');
        }

        for (const child of children) {
            this.validateNode(child);
        }
    }

    *nodes(node = this.root, depth = 0) {
        yield { node, depth };

        for (const child of node.Plans ?? []) {
            yield* this.nodes(child, depth + 1);
        }
    }
}

class PlanMetrics {
    static summarize(node) {
        const loops = node['Actual Loops'];
        const actualRows = node['Actual Rows'];
        const estimatedRows = node['Plan Rows'];

        const ratio = estimatedRows === 0
            ? (actualRows === 0 ? 1 : Infinity)
            : actualRows / estimatedRows;

        return {
            nodeType: node['Node Type'],
            relation: node['Relation Name'] ?? null,
            index: node['Index Name'] ?? null,
            estimatedRows,
            actualRows,
            loops,
            rowsAcrossLoops: actualRows * loops,
            actualTimePerLoop: node['Actual Total Time'],
            approximateTotalTime: node['Actual Total Time'] * loops,
            estimationRatio: ratio,
            sharedHits: node['Shared Hit Blocks'] ?? 0,
            sharedReads: node['Shared Read Blocks'] ?? 0,
            tempReads: node['Temp Read Blocks'] ?? 0,
            tempWrites: node['Temp Written Blocks'] ?? 0
        };
    }
}

class PerformancePolicy {
    constructor({
        slowQueryMs = 100,
        cardinalityRatio = 10,
        tempBlocksWarning = 0
    } = {}) {
        if (slowQueryMs < 0 || cardinalityRatio <= 1) {
            throw new RangeError('Invalid performance policy.');
        }

        this.slowQueryMs = slowQueryMs;
        this.cardinalityRatio = cardinalityRatio;
        this.tempBlocksWarning = tempBlocksWarning;
    }

    evaluate(plan) {
        const violations = [];

        if (plan.executionTime > this.slowQueryMs) {
            violations.push({
                severity: 'HIGH',
                category: 'EXECUTION_TIME',
                message: `Execution took ${plan.executionTime.toFixed(3)} ms.`
            });
        }

        for (const { node, depth } of plan.nodes()) {
            const metrics = PlanMetrics.summarize(node);
            const ratio = metrics.estimationRatio;

            if (
                ratio >= this.cardinalityRatio ||
                (ratio > 0 && ratio <= 1 / this.cardinalityRatio)
            ) {
                violations.push({
                    severity: 'MEDIUM',
                    category: 'CARDINALITY_ESTIMATION',
                    node: metrics.nodeType,
                    depth,
                    message:
                        `Estimated ${metrics.estimatedRows} rows, ` +
                        `observed ${metrics.actualRows} rows.`
                });
            }

            if (metrics.tempWrites > this.tempBlocksWarning) {
                violations.push({
                    severity: 'MEDIUM',
                    category: 'TEMPORARY_IO',
                    node: metrics.nodeType,
                    message:
                        `Temporary blocks written: ${metrics.tempWrites}.`
                });
            }

            if (
                metrics.nodeType === 'Seq Scan' &&
                metrics.actualRows > 10000
            ) {
                violations.push({
                    severity: 'LOW',
                    category: 'LARGE_SEQUENTIAL_SCAN',
                    relation: metrics.relation,
                    message:
                        'Review scan selectivity and index availability.'
                });
            }
        }

        return violations;
    }
}

class ExecutionMonitor extends EventEmitter {
    constructor(policy) {
        super();
        this.policy = policy;
        this.history = new Map();
    }

    analyze(queryId, document) {
        if (typeof queryId !== 'string' || !queryId.trim()) {
            throw new TypeError('Query identifier is required.');
        }

        const plan = new QueryExecutionPlan(document);
        const violations = this.policy.evaluate(plan);

        const result = {
            queryId,
            planningTimeMs: plan.planningTime,
            executionTimeMs: plan.executionTime,
            nodes: [...plan.nodes()].map(({ node, depth }) => ({
                depth,
                ...PlanMetrics.summarize(node)
            })),
            violations,
            timestamp: new Date().toISOString()
        };

        const previous = this.history.get(queryId) ?? [];
        previous.push(result);

        // Keep bounded history to prevent unbounded memory growth.
        if (previous.length > 100) {
            previous.shift();
        }

        this.history.set(queryId, previous);

        this.emit('analyzed', result);

        if (violations.length > 0) {
            this.emit('performance-warning', {
                queryId,
                violations
            });
        }

        return result;
    }

    getHistory(queryId) {
        return [...(this.history.get(queryId) ?? [])];
    }
}

class Benchmark {
    static percentile(sorted, percentile) {
        const position = Math.ceil(percentile * sorted.length) - 1;
        return sorted[Math.max(0, Math.min(position, sorted.length - 1))];
    }

    static summarize(samples) {
        if (!Array.isArray(samples) || samples.length === 0) {
            throw new TypeError('Benchmark samples cannot be empty.');
        }

        if (samples.some(
            value => !Number.isFinite(value) || value < 0
        )) {
            throw new TypeError('Invalid benchmark measurement.');
        }

        const sorted = [...samples].sort((a, b) => a - b);
        const mean = samples.reduce((sum, value) => sum + value, 0)
            / samples.length;

        const variance = samples.length > 1
            ? samples.reduce(
                (sum, value) => sum + (value - mean) ** 2,
                0
            ) / (samples.length - 1)
            : 0;

        return {
            count: samples.length,
            minimum: sorted[0],
            maximum: sorted.at(-1),
            median: Benchmark.percentile(sorted, 0.5),
            p95: Benchmark.percentile(sorted, 0.95),
            mean,
            standardDeviation: Math.sqrt(variance)
        };
    }

    static compare(before, after) {
        const oldStats = Benchmark.summarize(before);
        const newStats = Benchmark.summarize(after);

        return {
            before: oldStats,
            after: newStats,
            medianImprovementPercent: oldStats.median === 0
                ? 0
                : (
                    (oldStats.median - newStats.median)
                    / oldStats.median
                ) * 100
        };
    }
}

async function loadExplainFile(filePath) {
    const content = await fs.readFile(filePath, 'utf8');
    const parsed = JSON.parse(content);

    if (!Array.isArray(parsed) || !parsed[0]) {
        throw new PlanValidationError(
            'Expected PostgreSQL EXPLAIN JSON array.'
        );
    }

    return parsed[0];
}

function createSamplePlan() {
    return {
        'Planning Time': 0.35,
        'Execution Time': 3.72,
        Plan: {
            'Node Type': 'Hash Join',
            'Startup Cost': 15.0,
            'Total Cost': 180.0,
            'Plan Rows': 500,
            'Actual Startup Time': 0.45,
            'Actual Total Time': 3.5,
            'Actual Rows': 900,
            'Actual Loops': 1,
            'Shared Hit Blocks': 50,
            'Shared Read Blocks': 4,
            Plans: [
                {
                    'Node Type': 'Seq Scan',
                    'Relation Name': 'customers',
                    'Startup Cost': 0,
                    'Total Cost': 25,
                    'Plan Rows': 1000,
                    'Actual Startup Time': 0.02,
                    'Actual Total Time': 0.8,
                    'Actual Rows': 1000,
                    'Actual Loops': 1,
                    'Shared Hit Blocks': 20,
                    'Shared Read Blocks': 0,
                    Plans: []
                },
                {
                    'Node Type': 'Index Scan',
                    'Relation Name': 'orders',
                    'Index Name': 'idx_orders_customer',
                    'Startup Cost': 0.42,
                    'Total Cost': 100,
                    'Plan Rows': 500,
                    'Actual Startup Time': 0.03,
                    'Actual Total Time': 2.1,
                    'Actual Rows': 900,
                    'Actual Loops': 1,
                    'Shared Hit Blocks': 30,
                    'Shared Read Blocks': 4,
                    Plans: []
                }
            ]
        }
    };
}

async function main() {
    const monitor = new ExecutionMonitor(
        new PerformancePolicy({
            slowQueryMs: 100,
            cardinalityRatio: 10,
            tempBlocksWarning: 0
        })
    );

    monitor.on('analyzed', result => {
        console.log(`\nAnalyzed query: ${result.queryId}`);
        console.log(
            `Execution time: ${result.executionTimeMs.toFixed(3)} ms`
        );
        console.log(`Plan nodes: ${result.nodes.length}`);
    });

    monitor.on('performance-warning', event => {
        console.log('\nPerformance warnings:');

        for (const violation of event.violations) {
            console.log(
                `[${violation.severity}] ${violation.category}: ` +
                violation.message
            );
        }
    });

    const sample = createSamplePlan();
    const result = monitor.analyze('customer_orders', sample);

    console.log('\nNODE DETAILS');

    for (const node of result.nodes) {
        console.log({
            depth: node.depth,
            type: node.nodeType,
            estimatedRows: node.estimatedRows,
            actualRows: node.actualRows,
            loops: node.loops,
            timeMs: node.approximateTotalTime
        });
    }

    console.log('\nBENCHMARK');

    console.log(Benchmark.compare(
        [20.1, 19.8, 20.5, 21.0, 19.9],
        [4.2, 4.0, 4.5, 4.1, 4.3]
    ));

    console.log('\nOPTIONAL EXTERNAL PLAN');

    try {
        const external = await loadExplainFile('explain_plan.json');
        const externalResult = monitor.analyze(
            'external_query',
            external
        );

        console.log(externalResult);
    } catch (error) {
        if (error.code === 'ENOENT') {
            console.log('No external explain_plan.json file supplied.');
        } else {
            throw error;
        }
    }

    console.log(
        '\nHistorical measurements:',
        monitor.getHistory('customer_orders').length
    );
}

main().catch(error => {
    console.error('Execution analysis failed:', error.message);
    process.exitCode = 1;
});
