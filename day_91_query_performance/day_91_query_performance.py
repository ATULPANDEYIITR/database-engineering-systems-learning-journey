#!/usr/bin/env python3
"""
Query Performance Analyzer

Models query telemetry, identifies slow queries, detects performance
bottlenecks, ranks query fingerprints, and generates optimization advice.

Python 3.10+
Standard-library dependencies only.
"""

from __future__ import annotations

import json
import logging
import re
import statistics
import time
from collections import defaultdict
from dataclasses import asdict, dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any, Optional


logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s"
)

logger = logging.getLogger("query_performance")


class Severity(Enum):
    LOW = "LOW"
    MEDIUM = "MEDIUM"
    HIGH = "HIGH"
    CRITICAL = "CRITICAL"


class BottleneckType(Enum):
    SLOW_EXECUTION = "SLOW_EXECUTION"
    HIGH_FREQUENCY = "HIGH_FREQUENCY"
    HIGH_TOTAL_TIME = "HIGH_TOTAL_TIME"
    HIGH_VARIANCE = "HIGH_VARIANCE"
    LARGE_RESULT_SET = "LARGE_RESULT_SET"
    RESOURCE_INTENSIVE = "RESOURCE_INTENSIVE"


@dataclass(frozen=True)
class QueryEvent:
    query_id: str
    sql: str
    duration_ms: float
    rows_returned: int
    timestamp: float
    database: str = "application_db"
    cpu_ms: float = 0.0
    logical_reads: int = 0
    physical_reads: int = 0
    wait_ms: float = 0.0
    error: Optional[str] = None

    def __post_init__(self) -> None:
        if not self.query_id.strip():
            raise ValueError("Query ID cannot be empty")

        if not self.sql.strip():
            raise ValueError("SQL statement cannot be empty")

        if self.duration_ms < 0:
            raise ValueError("Duration cannot be negative")

        if self.rows_returned < 0:
            raise ValueError("Rows returned cannot be negative")

        if min(
            self.cpu_ms,
            self.logical_reads,
            self.physical_reads,
            self.wait_ms
        ) < 0:
            raise ValueError("Resource metrics cannot be negative")


@dataclass
class PerformancePolicy:
    slow_query_ms: float = 500.0
    critical_query_ms: float = 2000.0
    high_frequency_count: int = 100
    high_total_time_ms: float = 10000.0
    high_variance_ms: float = 500.0
    large_result_rows: int = 10000

    def validate(self) -> None:
        if self.slow_query_ms < 0:
            raise ValueError("Slow-query threshold cannot be negative")

        if self.critical_query_ms < self.slow_query_ms:
            raise ValueError(
                "Critical threshold must be at least the slow threshold"
            )

        if min(
            self.high_frequency_count,
            self.high_total_time_ms,
            self.high_variance_ms,
            self.large_result_rows
        ) < 0:
            raise ValueError("Policy thresholds cannot be negative")


@dataclass
class QueryStatistics:
    fingerprint: str
    executions: int
    total_time_ms: float
    average_time_ms: float
    median_time_ms: float
    p95_time_ms: float
    maximum_time_ms: float
    standard_deviation_ms: float
    total_rows: int
    total_logical_reads: int
    total_physical_reads: int
    total_cpu_ms: float
    total_wait_ms: float
    errors: int
    severity: str
    bottlenecks: list[str] = field(default_factory=list)


class QueryNormalizer:
    """Normalizes SQL to group similar statements."""

    LITERAL_PATTERN = re.compile(
        r"""'(?:''|[^'])*'|(?<![\w.])\d+(?:\.\d+)?(?![\w.])"""
    )

    @classmethod
    def normalize(cls, sql: str) -> str:
        sql = re.sub(r"/\*.*?\*/", " ", sql, flags=re.DOTALL)
        sql = re.sub(r"--[^\n]*", " ", sql)
        sql = cls.LITERAL_PATTERN.sub("?", sql)
        sql = re.sub(r"\s+", " ", sql)
        return sql.strip().lower()

    @classmethod
    def fingerprint(cls, sql: str) -> str:
        import hashlib

        normalized = cls.normalize(sql)
        return hashlib.sha256(
            normalized.encode("utf-8")
        ).hexdigest()[:16]


class QueryProfiler:
    """Collects query events and aggregates execution metrics."""

    def __init__(self, policy: PerformancePolicy):
        policy.validate()
        self.policy = policy
        self.events: list[QueryEvent] = []
        self._fingerprints: dict[str, list[QueryEvent]] = defaultdict(list)

    def record(self, event: QueryEvent) -> None:
        fingerprint = QueryNormalizer.fingerprint(event.sql)
        self.events.append(event)
        self._fingerprints[fingerprint].append(event)

    def record_many(self, events: list[QueryEvent]) -> None:
        for event in events:
            self.record(event)

    @staticmethod
    def percentile(values: list[float], percentile: float) -> float:
        if not values:
            return 0.0

        ordered = sorted(values)
        index = max(
            0,
            min(
                len(ordered) - 1,
                int((len(ordered) - 1) * percentile)
                + (1 if percentile == 1.0 else 0)
            )
        )

        return ordered[index]

    def analyze(self, fingerprint: str) -> QueryStatistics:
        events = self._fingerprints.get(fingerprint)

        if not events:
            raise KeyError(f"Unknown query fingerprint: {fingerprint}")

        durations = [event.duration_ms for event in events]

        total_time = sum(durations)
        average = statistics.mean(durations)
        median = statistics.median(durations)
        p95 = self.percentile(durations, 0.95)
        maximum = max(durations)

        deviation = (
            statistics.pstdev(durations)
            if len(durations) > 1
            else 0.0
        )

        policy = self.policy
        bottlenecks: list[str] = []

        if maximum >= policy.slow_query_ms:
            bottlenecks.append(BottleneckType.SLOW_EXECUTION.value)

        if len(events) >= policy.high_frequency_count:
            bottlenecks.append(BottleneckType.HIGH_FREQUENCY.value)

        if total_time >= policy.high_total_time_ms:
            bottlenecks.append(BottleneckType.HIGH_TOTAL_TIME.value)

        if deviation >= policy.high_variance_ms:
            bottlenecks.append(BottleneckType.HIGH_VARIANCE.value)

        if sum(e.rows_returned for e in events) >= (
            policy.large_result_rows * len(events)
        ):
            bottlenecks.append(BottleneckType.LARGE_RESULT_SET.value)

        if any(
            e.logical_reads > 100000
            or e.physical_reads > 10000
            or e.wait_ms > e.duration_ms * 0.5
            for e in events
        ):
            bottlenecks.append(BottleneckType.RESOURCE_INTENSIVE.value)

        severity = self._severity(maximum, total_time, bottlenecks)

        return QueryStatistics(
            fingerprint=fingerprint,
            executions=len(events),
            total_time_ms=round(total_time, 2),
            average_time_ms=round(average, 2),
            median_time_ms=round(median, 2),
            p95_time_ms=round(p95, 2),
            maximum_time_ms=round(maximum, 2),
            standard_deviation_ms=round(deviation, 2),
            total_rows=sum(e.rows_returned for e in events),
            total_logical_reads=sum(e.logical_reads for e in events),
            total_physical_reads=sum(e.physical_reads for e in events),
            total_cpu_ms=round(sum(e.cpu_ms for e in events), 2),
            total_wait_ms=round(sum(e.wait_ms for e in events), 2),
            errors=sum(e.error is not None for e in events),
            severity=severity.value,
            bottlenecks=bottlenecks
        )

    def _severity(
        self,
        maximum: float,
        total: float,
        bottlenecks: list[str]
    ) -> Severity:
        if maximum >= self.policy.critical_query_ms:
            return Severity.CRITICAL

        if (
            maximum >= self.policy.slow_query_ms
            or BottleneckType.HIGH_TOTAL_TIME.value in bottlenecks
        ):
            return Severity.HIGH

        if bottlenecks:
            return Severity.MEDIUM

        return Severity.LOW

    def analyze_all(self) -> list[QueryStatistics]:
        results = [
            self.analyze(fingerprint)
            for fingerprint in self._fingerprints
        ]

        return sorted(
            results,
            key=lambda result: (
                result.total_time_ms,
                result.maximum_time_ms
            ),
            reverse=True
        )

    def slow_events(self) -> list[QueryEvent]:
        return sorted(
            (
                event for event in self.events
                if event.duration_ms >= self.policy.slow_query_ms
            ),
            key=lambda event: event.duration_ms,
            reverse=True
        )


class RecommendationEngine:
    """Produces evidence-based optimization suggestions."""

    @staticmethod
    def recommend(
        statistics: QueryStatistics,
        sql: str
    ) -> list[str]:
        recommendations: list[str] = []
        normalized = sql.lower()

        if "select *" in normalized:
            recommendations.append(
                "Select only the columns required by the application."
            )

        if "like '%" in normalized:
            recommendations.append(
                "Leading-wildcard searches may prevent ordinary "
                "B-tree index usage. Evaluate full-text or trigram indexing."
            )

        if "order by" in normalized and "limit" in normalized:
            recommendations.append(
                "Evaluate an index matching the filter and ordering columns."
            )

        if "join" in normalized:
            recommendations.append(
                "Inspect join order, join cardinality, and indexes on "
                "join keys using the database execution plan."
            )

        if statistics.bottlenecks:
            if BottleneckType.HIGH_FREQUENCY.value in statistics.bottlenecks:
                recommendations.append(
                    "Investigate caching, batching, and repeated execution."
                )

            if BottleneckType.HIGH_VARIANCE.value in statistics.bottlenecks:
                recommendations.append(
                    "Investigate parameter sensitivity, lock waits, "
                    "data skew, and plan instability."
                )

            if BottleneckType.RESOURCE_INTENSIVE.value in statistics.bottlenecks:
                recommendations.append(
                    "Inspect buffer reads, CPU consumption, and wait events."
                )

            if BottleneckType.LARGE_RESULT_SET.value in statistics.bottlenecks:
                recommendations.append(
                    "Review pagination, filtering, and result-set size."
                )

        if not recommendations:
            recommendations.append(
                "Continue monitoring. No immediate optimization action "
                "is indicated by the configured thresholds."
            )

        return recommendations


class SQLitePlanInspector:
    """Demonstrates execution-plan inspection using SQLite."""

    @staticmethod
    def inspect(connection: Any, sql: str) -> list[str]:
        if not sql.lstrip().lower().startswith("select"):
            raise ValueError("Only SELECT statements are accepted")

        if ";" in sql.rstrip().rstrip(";"):
            raise ValueError("Multiple SQL statements are not accepted")

        cursor = connection.execute(
            "EXPLAIN QUERY PLAN " + sql
        )

        return [str(row) for row in cursor.fetchall()]


def create_demo_database():
    import sqlite3

    connection = sqlite3.connect(":memory:")

    connection.execute("""
        CREATE TABLE orders (
            order_id INTEGER PRIMARY KEY,
            customer_id INTEGER NOT NULL,
            status TEXT NOT NULL,
            amount REAL NOT NULL,
            created_at TEXT NOT NULL
        )
    """)

    connection.executemany(
        """
        INSERT INTO orders
        (order_id, customer_id, status, amount, created_at)
        VALUES (?, ?, ?, ?, ?)
        """,
        [
            (
                i,
                i % 100,
                "completed" if i % 2 == 0 else "pending",
                float(i * 10),
                "2026-11-30"
            )
            for i in range(1, 1001)
        ]
    )

    return connection


def generate_sample_events() -> list[QueryEvent]:
    now = time.time()

    definitions = [
        (
            "SELECT * FROM orders WHERE customer_id = 42",
            [45, 60, 80, 120, 250, 310, 65],
            100
        ),
        (
            "SELECT status, SUM(amount) FROM orders GROUP BY status",
            [850, 910, 1200, 1600, 2300],
            1000
        ),
        (
            "SELECT order_id FROM orders WHERE status = 'pending'",
            [12, 15, 14, 18, 20],
            500
        ),
        (
            "SELECT * FROM orders WHERE customer_id = 78",
            [2100, 2500, 1800],
            100
        )
    ]

    events: list[QueryEvent] = []
    counter = 1

    for sql, durations, rows in definitions:
        for duration in durations:
            events.append(
                QueryEvent(
                    query_id=f"Q-{counter:04d}",
                    sql=sql,
                    duration_ms=duration,
                    rows_returned=rows,
                    timestamp=now + counter,
                    cpu_ms=duration * 0.55,
                    logical_reads=int(duration * 10),
                    physical_reads=int(duration * 0.1),
                    wait_ms=duration * 0.15,
                    error=None
                )
            )
            counter += 1

    return events


def export_report(
    profiler: QueryProfiler,
    output_path: str
) -> None:
    report = []

    for result in profiler.analyze_all():
        events = profiler._fingerprints[result.fingerprint]

        report.append({
            "statistics": asdict(result),
            "sql_examples": list(dict.fromkeys(
                event.sql for event in events
            )),
            "recommendations": RecommendationEngine.recommend(
                result,
                events[0].sql
            )
        })

    path = Path(output_path)
    path.write_text(
        json.dumps(report, indent=2),
        encoding="utf-8"
    )


def main() -> None:
    policy = PerformancePolicy(
        slow_query_ms=500,
        critical_query_ms=2000,
        high_frequency_count=100,
        high_total_time_ms=10000,
        high_variance_ms=500,
        large_result_rows=10000
    )

    profiler = QueryProfiler(policy)
    profiler.record_many(generate_sample_events())

    print("\nQUERY PERFORMANCE REPORT")
    print("=" * 75)

    for result in profiler.analyze_all():
        print(f"\nFingerprint: {result.fingerprint}")
        print(f"Severity: {result.severity}")
        print(f"Executions: {result.executions}")
        print(f"Average: {result.average_time_ms} ms")
        print(f"P95: {result.p95_time_ms} ms")
        print(f"Maximum: {result.maximum_time_ms} ms")
        print(f"Total time: {result.total_time_ms} ms")
        print(f"Bottlenecks: {result.bottlenecks}")

        sql = profiler._fingerprints[result.fingerprint][0].sql

        for recommendation in RecommendationEngine.recommend(
            result,
            sql
        ):
            print(f"  - {recommendation}")

    print("\nSLOWEST INDIVIDUAL EXECUTIONS")
    print("=" * 75)

    for event in profiler.slow_events():
        print(
            f"{event.query_id}: "
            f"{event.duration_ms:.2f} ms | "
            f"{event.sql}"
        )

    connection = create_demo_database()

    print("\nSQLITE EXECUTION PLAN")
    print("=" * 75)

    plan = SQLitePlanInspector.inspect(
        connection,
        """
        SELECT order_id, amount
        FROM orders
        WHERE customer_id = 42
        """
    )

    for item in plan:
        print(item)

    connection.execute(
        "CREATE INDEX idx_orders_customer "
        "ON orders(customer_id)"
    )

    print("\nEXECUTION PLAN AFTER INDEX CREATION")

    for item in SQLitePlanInspector.inspect(
        connection,
        """
        SELECT order_id, amount
        FROM orders
        WHERE customer_id = 42
        """
    ):
        print(item)

    export_report(profiler, "query_performance_report.json")

    print("\nReport saved to query_performance_report.json")

    connection.close()


if __name__ == "__main__":
    main()
