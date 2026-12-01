'use strict';

/*
 * Reading Query Execution Plans
 * Event-driven PostgreSQL execution-plan analysis.
 *
 * Runtime: Node.js 18+
 * Dependencies: None
 *
 * Capabilities:
 * - Recursive JSON plan inspection
 * - Event-driven diagnostic processing
 * - Cardinality estimation analysis
 * - Join and scan identification
 * - Buffer and temporary I/O inspection
 * - Bottleneck ranking
 * - Concurrent plan processing
 * - Safe JSON report export
 */

const fs = require('node:fs/promises');
const path = require('node:path');
const EventEmitter = require('node:events');
const { performance } = require('node:perf_hooks');

const Severity = Object.freeze({
    INFO: 'INFO',
    WARNING: 'WARNING',
    CRITICAL: 'CRITICAL'
});

class PlanValidationError extends Error {
    constructor(message) {
        super(message);
        this.name = 'PlanValidationError';
    }
}

class ExecutionNode {
    constructor(raw, depth = 0) {
        if (depth > 200) {
            throw new PlanValidationError('Maximum plan depth exceeded.');
        }

        if (!raw || typeof raw !== 'object' || Array.isArray(raw)) {
            throw new PlanValidationError('Invalid execution node.');
        }

        if (typeof raw['Node Type'] !== 'string') {
            throw new PlanValidationError('Missing Node Type.');
        }

        const children = raw.Plans ?? [];

        if (!Array.isArray(children)) {
            throw new PlanValidationError('Plans must be an array.');
        }

        this.type = raw['Node Type'];
        this.relation = raw['Relation Name'] ?? null;
        this.index = raw['Index Name'] ?? null;
        this.cost = this.number(raw['Total Cost'] ?? 0);
        this.startupCost = this.number(raw['Startup Cost'] ?? 0);
        this.estimatedRows = this.number(raw['Plan Rows'] ?? 0);

        this.actualRows = raw['Actual Rows'] == null
            ? null
            : this.number(raw['Actual Rows']);

        this.loops = raw['Actual Loops'] == null
            ? null
            : this.number(raw['Actual Loops']);

        this.actualTime = raw['Actual Total Time'] == null
            ? null
            : this.number(raw['Actual Total Time']);

        this.sharedReads = this.number(
            raw['Shared Read Blocks'] ?? 0
        );

        this.sharedHits = this.number(
            raw['Shared Hit Blocks'] ?? 0
        );

        this.tempWrites = this.number(
            raw['Temp Written Blocks'] ?? 0
        );

        this.sortMethod = raw['Sort Method'] ?? null;
        this.sortSpaceType = raw['Sort Space Type'] ?? null;
        this.filter = raw.Filter ?? null;
        this.indexCondition = raw['Index Cond'] ?? null;

        this.children = children.map(
            child => new ExecutionNode(child, depth + 1)
        );
    }

    number(value) {
        if (
            typeof value !== 'number' ||
            !Number.isFinite(value) ||
            value < 0
        ) {
            throw new PlanValidationError(
                `Invalid numeric plan value: ${value}`
            );
        }

        return value;
    }

    get cardinalityError() {
        if (this.actualRows === null) return null;

        const estimated = this.estimatedRows;
        const actual = this.actualRows;

        if (estimated === 0 && actual === 0) return 1;
        if (estimated === 0 || actual === 0) return Infinity;

        return Math.max(
            estimated / actual,
            actual / estimated
        );
    }

    get actualTotalRows() {
        if (this.actualRows === null) return null;
        return this.actualRows * (this.loops ?? 1);
    }

    flatten() {
        const result = [];
        const stack = [this];

        while (stack.length) {
            const current = stack.pop();
            result.push(current);

            for (let i = current.children.length - 1; i >= 0; i--) {
                stack.push(current.children[i]);
            }
        }

        return result;
    }
}

class DiagnosticEngine extends EventEmitter {
    constructor(options = {}) {
        super();

        this.cardinalityThreshold =
            options.cardinalityThreshold ?? 10;

        this.nestedLoopThreshold =
            options.nestedLoopThreshold ?? 10000;

        if (
            !Number.isFinite(this.cardinalityThreshold) ||
            this.cardinalityThreshold <= 1
        ) {
            throw new RangeError('Cardinality threshold must exceed 1.');
        }

        if (
            !Number.isFinite(this.nestedLoopThreshold) ||
            this.nestedLoopThreshold < 1
        ) {
            throw new RangeError('Invalid nested-loop threshold.');
        }

        this.rules = new Map([
            ['Seq Scan', this.checkSequentialScan],
            ['Index Scan', this.checkIndexScan],
            ['Index Only Scan', this.checkIndexOnlyScan],
            ['Nested Loop', this.checkNestedLoop],
            ['Hash Join', this.checkHashJoin],
            ['Merge Join', this.checkMergeJoin],
            ['Sort', this.checkSort],
            ['Incremental Sort', this.checkSort]
        ]);
    }

    finding(node, severity, category, message) {
        const result = {
            severity,
            category,
            node: node.type,
            relation: node.relation,
            message
        };

        this.emit('finding', result);
        return result;
    }

    checkSequentialScan(node) {
        return this.finding(
            node,
            node.estimatedRows > 1000
                ? Severity.WARNING
                : Severity.INFO,
            'SEQUENTIAL_SCAN',
            'Sequential scan detected. Evaluate table size, filter selectivity and index usefulness.'
        );
    }

    checkIndexScan(node) {
        return this.finding(
            node,
            Severity.INFO,
            'INDEX_SCAN',
            `Index access detected: ${node.index ?? 'unnamed index'}.`
        );
    }

    checkIndexOnlyScan(node) {
        return this.finding(
            node,
            Severity.INFO,
            'INDEX_ONLY_SCAN',
            'Index-only access detected. Verify visibility-map effectiveness.'
        );
    }

    checkNestedLoop(node) {
        if (node.children.length < 2) return null;

        const outer = node.children[0].actualTotalRows;
        const inner = node.children[1].actualTotalRows;

        if (outer === null || inner === null) return null;

        const work = outer * Math.max(inner, 1);

        if (work < this.nestedLoopThreshold) return null;

        return this.finding(
            node,
            Severity.WARNING,
            'NESTED_LOOP_WORKLOAD',
            `Potentially expensive row combinations: ${work}.`
        );
    }

    checkHashJoin(node) {
        return this.finding(
            node,
            Severity.INFO,
            'HASH_JOIN',
            'Hash join builds a hash table for one input and probes it using the other input.'
        );
    }

    checkMergeJoin(node) {
        return this.finding(
            node,
            Severity.INFO,
            'MERGE_JOIN',
            'Merge join processes ordered inputs using join keys.'
        );
    }

    checkSort(node) {
        const disk = node.sortSpaceType === 'Disk';

        return this.finding(
            node,
            disk ? Severity.WARNING : Severity.INFO,
            'SORT',
            `Sort method: ${node.sortMethod ?? 'not reported'}; storage: ${node.sortSpaceType ?? 'not reported'}.`
        );
    }

    analyzeNode(node) {
        const findings = [];

        const rule = this.rules.get(node.type);

        if (rule) {
            const result = rule.call(this, node);
            if (result) findings.push(result);
        }

        if (
            node.cardinalityError !== null &&
            node.cardinalityError >= this.cardinalityThreshold
        ) {
            findings.push(this.finding(
                node,
                Severity.CRITICAL,
                'CARDINALITY_MISMATCH',
                `Estimated-to-actual row error factor: ${node.cardinalityError}.`
            ));
        }

        if (node.tempWrites > 0) {
            findings.push(this.finding(
                node,
                Severity.WARNING,
                'TEMPORARY_IO',
                `${node.tempWrites} temporary blocks written. Investigate sort/hash memory pressure.`
            ));
        }

        if (node.sharedReads > 0) {
            findings.push(this.finding(
                node,
                Severity.INFO,
                'BUFFER_READ',
                `${node.sharedReads} shared blocks read from storage.`
            ));
        }

        return findings;
    }

    analyze(document) {
        const started = performance.now();

        if (!document || typeof document !== 'object') {
            throw new PlanValidationError('Invalid plan document.');
        }

        const envelope = Array.isArray(document)
            ? document[0]
            : document;

        if (!envelope || !envelope.Plan) {
            throw new PlanValidationError('Missing Plan property.');
        }

        const root = new ExecutionNode(envelope.Plan);
        const nodes = root.flatten();
        const findings = [];

        for (const node of nodes) {
            findings.push(...this.analyzeNode(node));
        }

        const report = {
            rootNode: root.type,
            nodeCount: nodes.length,
            totalCost: root.cost,
            estimatedRows: root.estimatedRows,
            planningTime: envelope['Planning Time'] ?? null,
            executionTime: envelope['Execution Time'] ?? null,
            analysisTime: performance.now() - started,
            findings,
            nodes
        };

        this.emit('analysisComplete', report);

        return report;
    }
}

class PlanRepository {
    constructor() {
        this.snapshots = new Map();
    }

    save(identifier, report) {
        if (
            typeof identifier !== 'string' ||
            !/^[a-zA-Z0-9_-]{1,80}$/.test(identifier)
        ) {
            throw new TypeError('Invalid snapshot identifier.');
        }

        this.snapshots.set(identifier, structuredClone(report));
    }

    get(identifier) {
        const report = this.snapshots.get(identifier);

        if (!report) {
            throw new Error(`Plan snapshot not found: ${identifier}`);
        }

        return structuredClone(report);
    }

    compare(firstId, secondId) {
        const first = this.get(firstId);
        const second = this.get(secondId);

        return {
            costDifference: second.totalCost - first.totalCost,
            nodeDifference: second.nodeCount - first.nodeCount,
            executionTimeDifference:
                first.executionTime == null ||
                second.executionTime == null
                    ? null
                    : second.executionTime - first.executionTime
        };
    }
}

class PlanService {
    constructor(engine = new DiagnosticEngine()) {
        this.engine = engine;
        this.repository = new PlanRepository();
    }

    async analyzeFile(filePath, identifier) {
        // File size is checked before parsing to limit memory consumption.
        const absolutePath = path.resolve(filePath);
        const stat = await fs.stat(absolutePath);

        if (stat.size > 20 * 1024 * 1024) {
            throw new Error('Plan file exceeds 20 MB limit.');
        }

        const content = await fs.readFile(absolutePath, 'utf8');
        const report = this.engine.analyze(JSON.parse(content));

        this.repository.save(identifier, report);

        return report;
    }

    async analyzeMany(inputs) {
        if (!Array.isArray(inputs)) {
            throw new TypeError('Inputs must be an array.');
        }

        const results = await Promise.allSettled(
            inputs.map(async ({ file, id }) => ({
                id,
                report: await this.analyzeFile(file, id)
            }))
        );

        return results.map((result, index) => ({
            input: inputs[index].id,
            status: result.status,
            value: result.status === 'fulfilled'
                ? result.value.report
                : undefined,
            error: result.status === 'rejected'
                ? result.reason.message
                : undefined
        }));
    }
}

function createSamplePlan() {
    return [{
        Plan: {
            'Node Type': 'Hash Join',
            'Join Type': 'Inner',
            'Startup Cost': 100,
            'Total Cost': 850,
            'Plan Rows': 5000,
            'Actual Rows': 4800,
            'Actual Loops': 1,
            Plans: [
                {
                    'Node Type': 'Seq Scan',
                    'Relation Name': 'orders',
                    'Startup Cost': 0,
                    'Total Cost': 500,
                    'Plan Rows': 100000,
                    'Actual Rows': 120000,
                    'Actual Loops': 1,
                    'Shared Read Blocks': 300
                },
                {
                    'Node Type': 'Hash',
                    'Startup Cost': 80,
                    'Total Cost': 80,
                    'Plan Rows': 5000,
                    'Actual Rows': 4800,
                    'Actual Loops': 1,
                    Plans: [
                        {
                            'Node Type': 'Seq Scan',
                            'Relation Name': 'customers',
                            'Startup Cost': 0,
                            'Total Cost': 80,
                            'Plan Rows': 5000,
                            'Actual Rows': 4800,
                            'Actual Loops': 1
                        }
                    ]
                }
            ]
        },
        'Planning Time': 1.2,
        'Execution Time': 18.5
    }];
}

function displayReport(report) {
    console.log('\nQUERY PLAN ANALYSIS');
    console.log('='.repeat(65));

    console.log(`Root node: ${report.rootNode}`);
    console.log(`Nodes: ${report.nodeCount}`);
    console.log(`Estimated cost: ${report.totalCost}`);
    console.log(`Planning time: ${report.planningTime} ms`);
    console.log(`Execution time: ${report.executionTime} ms`);

    console.log('\nDIAGNOSTIC FINDINGS');

    if (report.findings.length === 0) {
        console.log('No findings.');
    }

    for (const finding of report.findings) {
        console.log(
            `[${finding.severity}] ${finding.category}: ${finding.message}`
        );
    }
}

async function runTests() {
    const engine = new DiagnosticEngine();
    const report = engine.analyze(createSamplePlan());

    console.assert(report.rootNode === 'Hash Join');
    console.assert(report.nodeCount === 4);
    console.assert(report.executionTime === 18.5);

    const repository = new PlanRepository();

    repository.save('baseline', report);
    repository.save('candidate', {
        ...report,
        totalCost: 900
    });

    const comparison = repository.compare('baseline', 'candidate');

    console.assert(comparison.costDifference === 50);

    try {
        engine.analyze({ invalid: true });
        throw new Error('Invalid plan accepted.');
    } catch (error) {
        if (!(error instanceof PlanValidationError)) {
            throw error;
        }
    }

    console.log('All JavaScript validation tests passed.');
}

async function main() {
    const args = process.argv.slice(2);

    if (args.includes('--test')) {
        await runTests();
        return;
    }

    const engine = new DiagnosticEngine();

    engine.on('finding', finding => {
        if (finding.severity === Severity.CRITICAL) {
            process.stderr.write(
                `CRITICAL: ${finding.category}\n`
            );
        }
    });

    const service = new PlanService(engine);

    let report;

    const fileIndex = args.indexOf('--file');

    if (fileIndex >= 0 && args[fileIndex + 1]) {
        report = await service.analyzeFile(
            args[fileIndex + 1],
            'current'
        );
    } else {
        report = engine.analyze(createSamplePlan());
    }

    displayReport(report);

    const outputIndex = args.indexOf('--output');

    if (outputIndex >= 0 && args[outputIndex + 1]) {
        const destination = path.resolve(args[outputIndex + 1]);

        if (path.extname(destination).toLowerCase() !== '.json') {
            throw new Error('Output must have a .json extension.');
        }

        await fs.writeFile(
            destination,
            JSON.stringify(report, null, 2),
            { encoding: 'utf8', mode: 0o600 }
        );

        console.log(`Report saved: ${destination}`);
    }
}

main().catch(error => {
    console.error(`Execution failed: ${error.message}`);
    process.exitCode = 1;
});
