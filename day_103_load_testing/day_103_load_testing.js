#!/usr/bin/env node
"use strict";

/**
 * Concurrent load-testing simulator.
 * Measures throughput, request latency and concurrency.
 */

const { performance } = require("node:perf_hooks");

function parseArguments() {
    const args = {
        duration: 5,
        concurrency: 10,
        serviceMs: 10
    };

    const options = {
        "--duration": "duration",
        "--concurrency": "concurrency",
        "--service-ms": "serviceMs"
    };

    for (let i = 2; i < process.argv.length; i++) {
        const key = options[process.argv[i]];

        if (!key || i + 1 >= process.argv.length) {
            throw new Error(`Invalid argument: ${process.argv[i]}`);
        }

        const value = Number(process.argv[++i]);

        if (!Number.isFinite(value)) {
            throw new Error(`Invalid numeric value for ${key}.`);
        }

        args[key] = value;
    }

    return args;
}

function validate(config) {
    if (config.duration <= 0 || config.duration > 3600) {
        throw new Error("Duration must be between 0 and 3600 seconds.");
    }

    if (!Number.isInteger(config.concurrency) ||
        config.concurrency < 1 ||
        config.concurrency > 1000) {
        throw new Error("Concurrency must be an integer between 1 and 1000.");
    }

    if (!Number.isInteger(config.serviceMs) ||
        config.serviceMs < 1 ||
        config.serviceMs > 60000) {
        throw new Error("Service time must be between 1 and 60000 ms.");
    }
}

function sleep(milliseconds) {
    return new Promise(resolve => setTimeout(resolve, milliseconds));
}

function percentile(values, p) {
    if (values.length === 0) return 0;

    const sorted = [...values].sort((a, b) => a - b);
    const position = (sorted.length - 1) * p / 100;
    const lower = Math.floor(position);
    const upper = Math.ceil(position);

    return sorted[lower] +
        (sorted[upper] - sorted[lower]) * (position - lower);
}

async function runLoadTest(config) {
    validate(config);

    const latencies = [];
    let completed = 0;
    let active = 0;
    let maxActive = 0;

    const start = performance.now();
    const deadline = start + config.duration * 1000;

    async function worker() {
        while (performance.now() < deadline) {
            const requestStart = performance.now();

            active++;
            maxActive = Math.max(maxActive, active);

            try {
                await sleep(config.serviceMs);

                const latency = performance.now() - requestStart;
                latencies.push(latency);
                completed++;
            } finally {
                active--;
            }
        }
    }

    const workers = Array.from(
        { length: config.concurrency },
        () => worker()
    );

    await Promise.all(workers);

    const elapsed = (performance.now() - start) / 1000;

    if (completed === 0) {
        throw new Error("No requests completed.");
    }

    const average = latencies.reduce((sum, value) => sum + value, 0)
        / latencies.length;

    return {
        duration: elapsed,
        completed,
        throughput: completed / elapsed,
        average,
        minimum: Math.min(...latencies),
        maximum: Math.max(...latencies),
        p50: percentile(latencies, 50),
        p95: percentile(latencies, 95),
        p99: percentile(latencies, 99),
        maxConcurrency: maxActive
    };
}

async function main() {
    try {
        const config = parseArguments();
        const result = await runLoadTest(config);

        console.log("\n========== LOAD TEST REPORT ==========");
        console.log(`Actual duration       : ${result.duration.toFixed(3)} seconds`);
        console.log(`Completed requests    : ${result.completed}`);
        console.log(`Throughput            : ${result.throughput.toFixed(2)} requests/sec`);
        console.log(`Average latency       : ${result.average.toFixed(3)} ms`);
        console.log(`Minimum latency       : ${result.minimum.toFixed(3)} ms`);
        console.log(`Maximum latency       : ${result.maximum.toFixed(3)} ms`);
        console.log(`P50 latency           : ${result.p50.toFixed(3)} ms`);
        console.log(`P95 latency           : ${result.p95.toFixed(3)} ms`);
        console.log(`P99 latency           : ${result.p99.toFixed(3)} ms`);
        console.log(`Maximum concurrency   : ${result.maxConcurrency}`);
        console.log("======================================\n");

    } catch (error) {
        console.error(`Load test failed: ${error.message}`);
        process.exitCode = 1;
    }
}

main();
