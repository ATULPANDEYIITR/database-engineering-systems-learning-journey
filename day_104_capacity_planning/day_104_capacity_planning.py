#!/usr/bin/env python3
"""
Capacity Planning Calculator
Plans CPU, memory, storage, and IOPS capacity using annual growth,
target utilization, and additional operational headroom.

Python 3.9+
"""

import argparse
import json
import math
import sys


DEFAULTS = [16, 64, 10, 12000, 0.25, 3, 0.70, 0.20]


def validate_inputs(values):
    if len(values) != 8:
        raise ValueError("Exactly 8 input values are required.")

    cpu, memory, storage, iops, growth, years, utilization, headroom = values

    if any(not math.isfinite(v) for v in values):
        raise ValueError("All inputs must be finite numbers.")

    if cpu <= 0 or memory <= 0 or storage <= 0 or iops <= 0:
        raise ValueError("Current capacity values must be positive.")

    if not 0 <= growth <= 5:
        raise ValueError("Annual growth must be between 0 and 5 (0%-500%).")

    if not years.is_integer() or not 0 <= years <= 30:
        raise ValueError("Planning years must be an integer between 0 and 30.")

    if not 0 < utilization <= 1:
        raise ValueError("Target utilization must be greater than 0 and at most 1.")

    if not 0 <= headroom <= 2:
        raise ValueError("Headroom must be between 0 and 2 (0%-200%).")


def calculate_capacity(values):
    validate_inputs(values)

    cpu, memory, storage, iops, growth, years, utilization, headroom = values

    growth_factor = (1 + growth) ** int(years)
    provisioning_factor = (1 + headroom) / utilization

    metrics = {
        "CPU (vCPU)": cpu,
        "Memory (GB)": memory,
        "Storage (TB)": storage,
        "IOPS": iops,
    }

    results = {}

    for metric, current in metrics.items():
        projected = current * growth_factor
        required = projected * provisioning_factor

        if not math.isfinite(required):
            raise OverflowError(f"Calculated capacity overflow for {metric}.")

        results[metric] = {
            "current": current,
            "projected_demand": round(projected, 2),
            "required_capacity": math.ceil(required),
        }

    return {
        "planning_years": int(years),
        "annual_growth_percent": growth * 100,
        "target_utilization_percent": utilization * 100,
        "headroom_percent": headroom * 100,
        "growth_factor": round(growth_factor, 4),
        "capacity": results,
    }


def main():
    parser = argparse.ArgumentParser(
        description="Infrastructure capacity planning calculator."
    )

    parser.add_argument(
        "values",
        nargs="*",
        type=float,
        metavar="VALUE",
        help=(
            "8 values: CPU memory_GB storage_TB IOPS "
            "growth_rate years target_utilization headroom"
        ),
    )

    args = parser.parse_args()

    try:
        values = args.values if args.values else DEFAULTS
        result = calculate_capacity(values)

        print(json.dumps(result, indent=4))

    except (ValueError, OverflowError) as error:
        print(f"Error: {error}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
