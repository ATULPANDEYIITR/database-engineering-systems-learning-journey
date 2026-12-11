"use strict";

/*
 * Performance Testing and Benchmarking Engine.
 * Node.js 18+
 *
 * Implements:
 * - Event-driven workload execution.
 * - Concurrent HTTP requests.
 * - Open-loop and closed-loop workload modes.
 * - Uniform, burst and exponential arrivals.
 * - Warm-up and measurement phases.
 * - Latency histograms and percentiles.
 * - Circuit breaking.
 * - JSON and CSV reporting.
 *
 * Usage:
 * node benchmark.js
 * node benchmark.js --url http://127.0.0.1:8000/ --concurrency 20
 * node benchmark.js --test
 */

const fs = require("node:fs/promises");
const path = require("node:path");
const { performance } = require("node:perf_hooks");
const { EventEmitter } = require("node:events");
const { randomInt, randomUUID } = require("node:crypto");

class ConfigurationError extends Error {}
class BenchmarkError extends Error {}

const WorkloadMode = Object.freeze({
    CLOSED: "closed",
    OPEN: "open"
});

const Distribution = Object.freeze({
    UNIFORM: "uniform",
    BURST: "burst",
    EXPONENTIAL: "exponential"
});

function parseArguments(argv) {
    const result = {
        url: "http://127.0.0.1:8000/",
        concurrency: 10,
        duration: 10,
        warmup: 2,
        timeout: 5000,
        rate: 20,
        mode: WorkloadMode.CLOSED,
        distribution: Distribution.UNIFORM,
        maxRequests: 100000,
        allowRemote: false,
        output: "benchmark-js.json",
        test: false
    };

    const allowed = new Set([
        "--url", "--concurrency", "--duration", "--warmup",
        "--timeout", "--rate", "--mode", "--distribution",
        "--max-requests", "--output"
    ]);

    for (let i = 0; i < argv.length; i++) {
        const key = argv[i];

        if (key === "--test") {
            result.test = true;
            continue;
        }

        if (key === "--allow-remote") {
            result.allowRemote = true;
            continue;
        }

        if (!allowed.has(key) || i + 1 >= argv.length) {
            throw new ConfigurationError(`Invalid argument: ${key}`);
        }

        const value = argv[++i];

        switch (key) {
            case "--url": result.url = value; break;
            case "--concurrency": result.concurrency = Number(value); break;
            case "--duration": result.duration = Number(value); break;
            case "--warmup": result.warmup = Number(value); break;
            case "--timeout": result.timeout = Number(value); break;
            case "--rate": result.rate = Number(value); break;
            case "--mode": result.mode = value; break;
            case "--distribution": result.distribution = value; break;
            case "--max-requests": result.maxRequests = Number(value); break;
            case "--output": result.output = value; break;
        }
    }

    return result;
}

function validateConfig(config) {
    let url;

    try {
        url = new URL(config.url);
    } catch {
        throw new ConfigurationError("Invalid target URL.");
    }

    if (!["http:", "https:"].includes(url.protocol)) {
        throw new ConfigurationError("Only HTTP and HTTPS are supported.");
    }

    if (url.username || url.password) {
        throw new ConfigurationError("URL credentials are prohibited.");
    }

    const numericRules = [
        ["concurrency", config.concurrency, 1, 500],
        ["duration", config.duration, 0.1, 3600],
        ["warmup", config.warmup, 0, 300],
        ["timeout", config.timeout, 100, 120000],
        ["rate", config.rate, 0.1, 100000],
        ["maxRequests", config.maxRequests, 1, 10000000]
    ];

    for (const [name, value, min, max] of numericRules) {
        if (!Number.isFinite(value) || value < min || value > max) {
            throw new ConfigurationError(`Invalid ${name}: ${value}`);
        }
    }

    if (!Object.values(WorkloadMode).includes(config.mode)) {
        throw new ConfigurationError("Invalid workload mode.");
    }

    if (!Object.values(Distribution).includes(config.distribution)) {
        throw new ConfigurationError("Invalid distribution.");
    }

    if (!config.allowRemote &&
        !["localhost", "127.0.0.1", "::1"].includes(url.hostname)) {
        throw new ConfigurationError(
            "Remote testing requires --allow-remote."
        );
    }

    return url;
}

class LatencyHistogram {
    constructor() {
        this.values = [];
    }

    add(milliseconds) {
        if (Number.isFinite(milliseconds) && milliseconds >= 0) {
            this.values.push(milliseconds);
        }
    }

    percentile(p) {
        if (this.values.length === 0) return 0;

        const sorted = [...this.values].sort((a, b) => a - b);
        const index = Math.max(0, Math.ceil(p * sorted.length) - 1);

        return Number(sorted[index].toFixed(3));
    }

    summary() {
        if (this.values.length === 0) {
            return {
                min: 0, mean: 0, median: 0,
                p90: 0, p95: 0, p99: 0, max: 0
            };
        }

        const sorted = [...this.values].sort((a, b) => a - b);
        const sum = sorted.reduce((total, value) => total + value, 0);

        return {
            min: Number(sorted[0].toFixed(3)),
            mean: Number((sum / sorted.length).toFixed(3)),
            median: this.percentile(0.50),
            p90: this.percentile(0.90),
            p95: this.percentile(0.95),
            p99: this.percentile(0.99),
            max: Number(sorted[sorted.length - 1].toFixed(3))
        };
    }
}

class WorkloadGenerator {
    constructor(config) {
        this.config = config;
        this.counter = 0;
    }

    nextDelay() {
        if (this.config.mode === WorkloadMode.CLOSED) return 0;

        const base = 1000 / this.config.rate;

        switch (this.config.distribution) {
            case Distribution.BURST:
                return randomInt(0, 4) === 0 ? base * 4 : 0;

            case Distribution.EXPONENTIAL:
                return -Math.log(Math.max(Math.random(), 1e-12)) * base;

            default:
                return base;
        }
    }

    nextUrl(baseUrl) {
        const url = new URL(baseUrl);
        url.searchParams.set("request_id", String(++this.counter));
        url.searchParams.set("run_id", this.config.runId);
        return url;
    }
}

class CircuitBreaker extends EventEmitter {
    constructor(threshold = 20) {
        super();
        this.threshold = threshold;
        this.failures = 0;
        this.open = false;
    }

    record(success) {
        if (success) {
            this.failures = 0;
            return;
        }

        this.failures++;

        if (!this.open && this.failures >= this.threshold) {
            this.open = true;
            this.emit("open", {
                failures: this.failures
            });
        }
    }
}

class BenchmarkEngine extends EventEmitter {
    constructor(config) {
        super();

        this.config = {
            ...config,
            runId: randomUUID()
        };

        this.baseUrl = validateConfig(this.config);
        this.generator = new WorkloadGenerator(this.config);
        this.latencies = new LatencyHistogram();
        this.statuses = new Map();
        this.errors = new Map();
        this.breaker = new CircuitBreaker();
        this.requests = 0;
        this.successes = 0;
        this.failures = 0;
        this.responseBytes = 0;
        this.abortController = new AbortController();

        this.breaker.on("open", details => {
            this.emit("circuitOpen", details);
            this.abortController.abort();
        });
    }

    increment(map, key) {
        map.set(key, (map.get(key) || 0) + 1);
    }

    async request() {
        const url = this.generator.nextUrl(this.baseUrl);
        const controller = new AbortController();

        const timeout = setTimeout(
            () => controller.abort(),
            this.config.timeout
        );

        const start = performance.now();

        try {
            const response = await fetch(url, {
                method: "GET",
                headers: {
                    "User-Agent": "NodePerformanceBenchmark/1.0",
                    "Accept": "application/json,text/plain"
                },
                signal: controller.signal
            });

            const body = await response.arrayBuffer();

            if (body.byteLength > 1024 * 1024) {
                throw new BenchmarkError("Response exceeds 1 MiB.");
            }

            this.responseBytes += body.byteLength;
            this.increment(this.statuses, String(response.status));

            const success = response.status >= 200 &&
                response.status < 400;

            if (success) {
                this.successes++;
            } else {
                this.failures++;
                this.increment(this.errors, `HTTP_${response.status}`);
            }

            this.latencies.add(performance.now() - start);
            this.breaker.record(success);

            this.emit("requestComplete", {
                status: response.status,
                success
            });

        } catch (error) {
            this.failures++;

            const category = error.name === "AbortError"
                ? "TIMEOUT_OR_ABORT"
                : error.message.includes("1 MiB")
                    ? "RESPONSE_TOO_LARGE"
                    : "NETWORK_ERROR";

            this.increment(this.errors, category);
            this.latencies.add(performance.now() - start);
            this.breaker.record(false);

            this.emit("requestError", {
                category,
                message: error.message
            });

        } finally {
            clearTimeout(timeout);
            this.requests++;
        }
    }

    async worker(deadline, warmup = false) {
        while (
            performance.now() < deadline &&
            !this.abortController.signal.aborted
        ) {
            if (!warmup && this.requests >= this.config.maxRequests) {
                break;
            }

            const delay = this.generator.nextDelay();

            if (delay > 0) {
                await new Promise(resolve => setTimeout(resolve, delay));
            }

            if (performance.now() >= deadline) break;

            if (!warmup && this.requests >= this.config.maxRequests) break;

            await this.request();
        }
    }

    async run() {
        this.emit("started", {
            runId: this.config.runId,
            target: this.baseUrl.href
        });

        if (this.config.warmup > 0) {
            const warmupDeadline =
                performance.now() + this.config.warmup * 1000;

            await Promise.all(
                Array.from(
                    { length: this.config.concurrency },
                    () => this.worker(warmupDeadline, true)
                )
            );
        }

        this.requests = 0;
        this.successes = 0;
        this.failures = 0;
        this.responseBytes = 0;
        this.statuses.clear();
        this.errors.clear();
        this.latencies = new LatencyHistogram();
        this.breaker = new CircuitBreaker();
        this.abortController = new AbortController();

        this.breaker.on("open", details => {
            this.emit("circuitOpen", details);
            this.abortController.abort();
        });

        const started = performance.now();
        const deadline = started + this.config.duration * 1000;

        await Promise.all(
            Array.from(
                { length: this.config.concurrency },
                () => this.worker(deadline)
            )
        );

        const actualDuration = (performance.now() - started) / 1000;

        const report = {
            runId: this.config.runId,
            target: this.baseUrl.href,
            workloadMode: this.config.mode,
            distribution: this.config.distribution,
            durationSeconds: Number(actualDuration.toFixed(3)),
            totalRequests: this.requests,
            successfulRequests: this.successes,
            failedRequests: this.failures,
            throughputRps: Number(
                (this.requests / Math.max(actualDuration, 0.000001)).toFixed(3)
            ),
            latencyMs: this.latencies.summary(),
            statusCodes: Object.fromEntries(this.statuses),
            errors: Object.fromEntries(this.errors),
            responseBytes: this.responseBytes
        };

        this.emit("completed", report);
        return report;
    }
}

function toCsv(report) {
    const rows = [["metric", "value"]];

    for (const [key, value] of Object.entries(report)) {
        rows.push([
            key,
            typeof value === "object"
                ? JSON.stringify(value)
                : String(value)
        ]);
    }

    return rows.map(row =>
        row.map(value => `"${String(value).replaceAll('"', '""')}"`).join(",")
    ).join("\n");
}

async function saveReport(report, output) {
    const absolute = path.resolve(output);
    const directory = path.dirname(absolute);

    await fs.mkdir(directory, { recursive: true });

    const temporary = `${absolute}.${randomUUID()}.tmp`;

    try {
        const content = output.endsWith(".csv")
            ? toCsv(report)
            : JSON.stringify(report, null, 2);

        await fs.writeFile(temporary, content + "\n", {
            encoding: "utf8",
            flag: "wx",
            mode: 0o600
        });

        await fs.rename(temporary, absolute);
    } catch (error) {
        await fs.rm(temporary, { force: true });
        throw error;
    }
}

async function runTests() {
    const histogram = new LatencyHistogram();

    [10, 20, 30, 40, 50].forEach(value => histogram.add(value));

    const result = histogram.summary();

    if (result.median !== 30) {
        throw new Error("Median calculation failed.");
    }

    if (result.p95 !== 50) {
        throw new Error("P95 calculation failed.");
    }

    const breaker = new CircuitBreaker(2);
    breaker.record(false);

    if (breaker.open) {
        throw new Error("Circuit opened too early.");
    }

    breaker.record(false);

    if (!breaker.open) {
        throw new Error("Circuit failed to open.");
    }

    const empty = new LatencyHistogram().summary();

    if (empty.p99 !== 0) {
        throw new Error("Empty histogram handling failed.");
    }

    console.log("All JavaScript tests passed.");
}

async function main() {
    const config = parseArguments(process.argv.slice(2));

    if (config.test) {
        await runTests();
        return;
    }

    const engine = new BenchmarkEngine(config);

    engine.on("started", event => {
        console.log(`Benchmark started: ${event.runId}`);
        console.log(`Target: ${event.target}`);
    });

    engine.on("circuitOpen", () => {
        console.error("Circuit breaker opened. Stopping workload.");
    });

    engine.on("requestError", event => {
        if (event.category !== "TIMEOUT_OR_ABORT") {
            process.stderr.write(`${event.category}: ${event.message}\n`);
        }
    });

    const report = await engine.run();

    console.log(JSON.stringify(report, null, 2));

    await saveReport(report, config.output);
    console.log(`Report saved to ${path.resolve(config.output)}`);
}

main().catch(error => {
    console.error(`Benchmark failed: ${error.message}`);
    process.exitCode = 1;
});
