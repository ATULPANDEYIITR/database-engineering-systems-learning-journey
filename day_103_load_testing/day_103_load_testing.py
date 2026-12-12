#!/usr/bin/env python3
"""Concurrent load-testing simulator with throughput and latency analysis."""

import argparse
import math
import statistics
import threading
import time
from collections import Counter


def percentile(values, percentile_value):
    if not values:
        return 0.0
    ordered = sorted(values)
    position = (len(ordered) - 1) * percentile_value / 100
    lower = math.floor(position)
    upper = math.ceil(position)
    if lower == upper:
        return ordered[lower]
    return ordered[lower] * (upper - position) + ordered[upper] * (position - lower)


def simulate_request(service_ms):
    """Simulate a request with a configurable service time."""
    time.sleep(service_ms / 1000)


def run_load_test(duration, concurrency, service_ms):
    if duration <= 0 or duration > 3600:
        raise ValueError("Duration must be between 0 and 3600 seconds.")
    if concurrency < 1 or concurrency > 1000:
        raise ValueError("Concurrency must be between 1 and 1000.")
    if service_ms < 1 or service_ms > 60000:
        raise ValueError("Service time must be between 1 and 60000 ms.")

    latencies = []
    latency_lock = threading.Lock()
    active_requests = 0
    max_active = 0
    completed = 0
    deadline = time.perf_counter() + duration
    start = time.perf_counter()

    def worker():
        nonlocal active_requests, max_active, completed

        while time.perf_counter() < deadline:
            request_start = time.perf_counter()

            with latency_lock:
                active_requests += 1
                max_active = max(max_active, active_requests)

            try:
                simulate_request(service_ms)
                latency = (time.perf_counter() - request_start) * 1000

                with latency_lock:
                    latencies.append(latency)
                    completed += 1
            finally:
                with latency_lock:
                    active_requests -= 1

    workers = [
        threading.Thread(target=worker, daemon=True)
        for _ in range(concurrency)
    ]

    for worker_thread in workers:
        worker_thread.start()

    for worker_thread in workers:
        worker_thread.join()

    elapsed = time.perf_counter() - start

    if not latencies:
        raise RuntimeError("No requests completed during the test.")

    return {
        "duration": elapsed,
        "completed": completed,
        "throughput": completed / elapsed,
        "average": statistics.mean(latencies),
        "minimum": min(latencies),
        "maximum": max(latencies),
        "p50": percentile(latencies, 50),
        "p95": percentile(latencies, 95),
        "p99": percentile(latencies, 99),
        "max_concurrency": max_active,
        "latencies": latencies,
    }


def print_report(result):
    print("\n========== LOAD TEST REPORT ==========")
    print(f"Actual duration       : {result['duration']:.3f} seconds")
    print(f"Completed requests    : {result['completed']}")
    print(f"Throughput            : {result['throughput']:.2f} requests/sec")
    print(f"Average latency       : {result['average']:.3f} ms")
    print(f"Minimum latency       : {result['minimum']:.3f} ms")
    print(f"Maximum latency       : {result['maximum']:.3f} ms")
    print(f"P50 latency           : {result['p50']:.3f} ms")
    print(f"P95 latency           : {result['p95']:.3f} ms")
    print(f"P99 latency           : {result['p99']:.3f} ms")
    print(f"Maximum concurrency   : {result['max_concurrency']}")
    print("======================================\n")


def main():
    parser = argparse.ArgumentParser(
        description="Concurrent load-testing simulator."
    )
    parser.add_argument("--duration", type=float, default=5.0)
    parser.add_argument("--concurrency", type=int, default=10)
    parser.add_argument("--service-ms", type=int, default=10)

    args = parser.parse_args()

    try:
        result = run_load_test(
            args.duration,
            args.concurrency,
            args.service_ms
        )
        print_report(result)

    except (ValueError, RuntimeError, KeyboardInterrupt) as error:
        print(f"Load test failed: {error}")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
