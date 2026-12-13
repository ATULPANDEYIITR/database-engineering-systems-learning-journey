#!/usr/bin/env node
"use strict";

/**
 * Infrastructure Capacity Planning Calculator.
 * Requires Node.js 18 or later.
 *
 * Arguments:
 * CPU Memory_GB Storage_TB IOPS Growth_Rate Years
 * Target_Utilization Headroom
 */

const DEFAULTS = [16, 64, 10, 12000, 0.25, 3, 0.70, 0.20];

function validateInputs(values) {
    if (values.length !== 8) {
        throw new Error("Exactly 8 input values are required.");
    }

    if (!values.every(Number.isFinite)) {
        throw new Error("All inputs must be finite numbers.");
    }

    const [
        cpu,
        memory,
        storage,
        iops,
        growth,
        years,
        utilization,
        headroom
    ] = values;

    if ([cpu, memory, storage, iops].some(v => v <= 0)) {
        throw new Error("Current capacity values must be positive.");
    }

    if (growth < 0 || growth > 5) {
        throw new Error("Growth must be between 0 and 5.");
    }

    if (!Number.isInteger(years) || years < 0 || years > 30) {
        throw new Error("Years must be an integer between 0 and 30.");
    }

    if (utilization <= 0 || utilization > 1) {
        throw new Error("Utilization must be greater than 0 and at most 1.");
    }

    if (headroom < 0 || headroom > 2) {
        throw new Error("Headroom must be between 0 and 2.");
    }
}

function calculateCapacity(values) {
    validateInputs(values);

    const [
        cpu,
        memory,
        storage,
        iops,
        growth,
        years,
        utilization,
        headroom
    ] = values;

    const growthFactor = Math.pow(1 + growth, years);
    const provisioningFactor = (1 + headroom) / utilization;

    if (!Number.isFinite(growthFactor) ||
        !Number.isFinite(provisioningFactor)) {
        throw new Error("Calculation overflow.");
    }

    const metrics = {
        "CPU (vCPU)": cpu,
        "Memory (GB)": memory,
        "Storage (TB)": storage,
        "IOPS": iops
    };

    const capacity = {};

    for (const [name, current] of Object.entries(metrics)) {
        const projected = current * growthFactor;
        const required = projected * provisioningFactor;

        if (!Number.isFinite(projected) ||
            !Number.isSafeInteger(Math.ceil(required))) {
            throw new Error(`Capacity overflow for ${name}.`);
        }

        capacity[name] = {
            current,
            projected_demand: Number(projected.toFixed(2)),
            required_capacity: Math.ceil(required)
        };
    }

    return {
        planning_years: years,
        annual_growth_percent: growth * 100,
        target_utilization_percent: utilization * 100,
        headroom_percent: headroom * 100,
        growth_factor: Number(growthFactor.toFixed(4)),
        capacity
    };
}

function main() {
    try {
        const values = process.argv.slice(2).map(Number);

        const result = calculateCapacity(
            values.length === 0 ? DEFAULTS : values
        );

        console.log(JSON.stringify(result, null, 4));
    } catch (error) {
        console.error(`Error: ${error.message}`);
        process.exitCode = 1;
    }
}

if (require.main === module) {
    main();
}

module.exports = { calculateCapacity, validateInputs };
