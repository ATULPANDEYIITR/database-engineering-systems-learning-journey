#!/usr/bin/env python3
"""
Performance Engineering Project
Tune a deliberately slow database workload.

Demonstrates:
- Deliberately inefficient database queries.
- Query optimization using indexes.
- Elimination of N+1 queries.
- Query plan inspection.
- Execution-time benchmarking.
- Result consistency verification.

Requirements:
    Python 3.10+
    pip install psycopg[binary]

Environment:
    DATABASE_URL=postgresql://postgres:postgres@localhost:5432/performance_lab

Run:
    python performance_engineering.py
"""

from __future__ import annotations

import os
import statistics
import sys
import time
from dataclasses import dataclass
from typing import Any

try:
    import psycopg
    from psycopg.rows import dict_row
except ImportError:
    print("Install dependencies: pip install psycopg[binary]")
    sys.exit(1)


DATABASE_URL = os.getenv(
    "DATABASE_URL",
    "postgresql://postgres:postgres@localhost:5432/performance_lab",
)

CUSTOMER_COUNT = 2000
ORDERS_PER_CUSTOMER = 10
BENCHMARK_RUNS = 5


@dataclass
class BenchmarkResult:
    name: str
    average_ms: float
    median_ms: float
    minimum_ms: float
    maximum_ms: float


def execute_schema(conn: psycopg.Connection) -> None:
    """Create an isolated benchmark dataset."""

    with conn.cursor() as cur:
        cur.execute("""
            DROP TABLE IF EXISTS orders;
            DROP TABLE IF EXISTS customers;

            CREATE TABLE customers (
                id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                name VARCHAR(100) NOT NULL,
                email VARCHAR(255) NOT NULL UNIQUE,
                created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
            );

            CREATE TABLE orders (
                id BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
                customer_id BIGINT NOT NULL
                    REFERENCES customers(id),
                amount NUMERIC(12, 2) NOT NULL
                    CHECK (amount >= 0),
                status VARCHAR(20) NOT NULL,
                created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
            );
        """)

    conn.commit()


def populate_database(conn: psycopg.Connection) -> None:
    """Insert realistic benchmark data efficiently."""

    print("Generating benchmark dataset...")

    with conn.cursor() as cur:
        cur.execute("""
            INSERT INTO customers (name, email)
            SELECT
                'Customer ' || n,
                'customer' || n || '@example.com'
            FROM generate_series(1, %s) AS n;
        """, (CUSTOMER_COUNT,))

        cur.execute("""
            INSERT INTO orders (
                customer_id,
                amount,
                status,
                created_at
            )
            SELECT
                customer_id,
                (50 + (order_number * 13.75))::NUMERIC(12, 2),
                CASE
                    WHEN order_number % 3 = 0 THEN 'completed'
                    WHEN order_number % 3 = 1 THEN 'pending'
                    ELSE 'cancelled'
                END,
                NOW() - (
                    order_number || ' days'
                )::INTERVAL
            FROM generate_series(1, %s) AS customer_id
            CROSS JOIN generate_series(1, %s) AS order_number;
        """, (CUSTOMER_COUNT, ORDERS_PER_CUSTOMER))

    conn.commit()
    print("Dataset generated successfully.")


def clear_indexes(conn: psycopg.Connection) -> None:
    """Remove optimization indexes for the baseline benchmark."""

    with conn.cursor() as cur:
        cur.execute("DROP INDEX IF EXISTS idx_orders_customer_status;")
        cur.execute("DROP INDEX IF EXISTS idx_orders_created_at;")

    conn.commit()


def create_indexes(conn: psycopg.Connection) -> None:
    """Create indexes supporting frequent filtering and joining."""

    with conn.cursor() as cur:
        cur.execute("""
            CREATE INDEX idx_orders_customer_status
            ON orders (customer_id, status);
        """)

        cur.execute("""
            CREATE INDEX idx_orders_created_at
            ON orders (created_at);
        """)

        cur.execute("ANALYZE customers;")
        cur.execute("ANALYZE orders;")

    conn.commit()


def slow_workload(conn: psycopg.Connection) -> list[dict[str, Any]]:
    """
    Deliberately inefficient workload.

    Executes one customer query followed by one order query
    for every customer, creating an N+1 query problem.
    """

    results = []

    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute("""
            SELECT id, name, email
            FROM customers
            ORDER BY id;
        """)

        customers = cur.fetchall()

        for customer in customers:
            cur.execute("""
                SELECT
                    COUNT(*) AS total_orders,
                    COALESCE(SUM(amount), 0) AS total_amount
                FROM orders
                WHERE customer_id = %s
                  AND status = 'completed';
            """, (customer["id"],))

            order_data = cur.fetchone()

            results.append({
                "customer_id": customer["id"],
                "name": customer["name"],
                "total_orders": order_data["total_orders"],
                "total_amount": float(order_data["total_amount"]),
            })

    return results


def optimized_workload(
    conn: psycopg.Connection,
) -> list[dict[str, Any]]:
    """
    Optimized workload.

    Uses a single JOIN and GROUP BY instead of N+1 queries.
    """

    query = """
        SELECT
            c.id AS customer_id,
            c.name,
            COUNT(o.id) FILTER (
                WHERE o.status = 'completed'
            ) AS total_orders,
            COALESCE(
                SUM(o.amount) FILTER (
                    WHERE o.status = 'completed'
                ),
                0
            ) AS total_amount
        FROM customers c
        LEFT JOIN orders o
            ON o.customer_id = c.id
        GROUP BY c.id, c.name
        ORDER BY c.id;
    """

    with conn.cursor(row_factory=dict_row) as cur:
        cur.execute(query)
        rows = cur.fetchall()

    return [
        {
            "customer_id": row["customer_id"],
            "name": row["name"],
            "total_orders": row["total_orders"],
            "total_amount": float(row["total_amount"]),
        }
        for row in rows
    ]


def benchmark(
    conn: psycopg.Connection,
    name: str,
    workload,
) -> BenchmarkResult:
    """Measure workload execution time over repeated runs."""

    durations = []

    for _ in range(BENCHMARK_RUNS):
        start = time.perf_counter()
        workload(conn)
        elapsed = (time.perf_counter() - start) * 1000
        durations.append(elapsed)

    return BenchmarkResult(
        name=name,
        average_ms=statistics.mean(durations),
        median_ms=statistics.median(durations),
        minimum_ms=min(durations),
        maximum_ms=max(durations),
    )


def explain_query_plan(conn: psycopg.Connection) -> None:
    """Display PostgreSQL's execution plan."""

    query = """
        SELECT
            c.id,
            c.name,
            COUNT(o.id) FILTER (
                WHERE o.status = 'completed'
            ) AS total_orders,
            COALESCE(
                SUM(o.amount) FILTER (
                    WHERE o.status = 'completed'
                ),
                0
            ) AS total_amount
        FROM customers c
        LEFT JOIN orders o
            ON o.customer_id = c.id
        GROUP BY c.id, c.name
        ORDER BY c.id;
    """

    print("\nOptimized query execution plan:")

    with conn.cursor() as cur:
        cur.execute(
            "EXPLAIN (ANALYZE, BUFFERS, FORMAT TEXT) " + query
        )

        for row in cur.fetchall():
            print(row[0])


def print_results(result: BenchmarkResult) -> None:
    print(f"\n{result.name}")
    print(f"Average: {result.average_ms:.3f} ms")
    print(f"Median:  {result.median_ms:.3f} ms")
    print(f"Minimum: {result.minimum_ms:.3f} ms")
    print(f"Maximum: {result.maximum_ms:.3f} ms")


def main() -> None:
    try:
        with psycopg.connect(DATABASE_URL) as conn:
            print("Performance Engineering Benchmark")
            print("=" * 45)

            execute_schema(conn)
            populate_database(conn)

            clear_indexes(conn)

            slow_result = benchmark(
                conn,
                "Baseline N+1 workload",
                slow_workload,
            )

            slow_data = slow_workload(conn)

            create_indexes(conn)

            optimized_result = benchmark(
                conn,
                "Optimized JOIN workload",
                optimized_workload,
            )

            optimized_data = optimized_workload(conn)

            if slow_data != optimized_data:
                raise RuntimeError(
                    "Data consistency verification failed."
                )

            print_results(slow_result)
            print_results(optimized_result)

            improvement = (
                slow_result.average_ms / optimized_result.average_ms
                if optimized_result.average_ms > 0
                else float("inf")
            )

            reduction = (
                (1 - optimized_result.average_ms /
                 slow_result.average_ms) * 100
                if slow_result.average_ms > 0
                else 0
            )

            print("\nPerformance comparison")
            print("=" * 45)
            print(f"Speedup: {improvement:.2f}x")
            print(f"Execution-time reduction: {reduction:.2f}%")
            print(f"Verified customer records: {len(optimized_data)}")

            explain_query_plan(conn)

            print("\nBenchmark completed successfully.")

    except psycopg.Error as exc:
        print(f"Database error: {exc}", file=sys.stderr)
        sys.exit(1)
    except (RuntimeError, ValueError) as exc:
        print(f"Benchmark error: {exc}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
