#!/usr/bin/env python3
"""
EXPLAIN ANALYZE: Measuring Actual Query Execution

Models PostgreSQL execution-plan analysis using structured plan data.
Demonstrates execution time, actual rows, estimated rows, loops,
buffer activity, sequential scans, index scans, and performance diagnosis.

Python 3.10+
Standard library only.
"""

from __future__ import annotations

import json
import statistics
from dataclasses import dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any


class PlanType(Enum):
    SEQ_SCAN = "Seq Scan"
    INDEX_SCAN = "Index Scan"
    INDEX_ONLY_SCAN = "Index Only Scan"
    BITMAP_HEAP_SCAN = "Bitmap Heap Scan"
    NESTED_LOOP = "Nested Loop"
    HASH_JOIN = "Hash Join"
    MERGE_JOIN = "Merge Join"
    SORT = "Sort"
    AGGREGATE = "Aggregate"
    HASH_AGGREGATE = "HashAggregate"
    OTHER = "Other"


@dataclass
class PlanMetrics:
    node_type: str
    startup_cost: float
    total_cost: float
    plan_rows: float
    actual_startup_time: float
    actual_total_time: float
    actual_rows: float
    actual_loops: int
    shared_hit_blocks: int = 0
    shared_read_blocks: int = 0
    shared_dirtied_blocks: int = 0
    shared_written_blocks: int = 0
    temp_read_blocks: int = 0
    temp_written_blocks: int = 0
    index_name: str | None = None
    relation_name: str | None = None
    children: list["PlanMetrics"] = field(default_factory=list)

    @property
    def total_actual_rows(self) -> float:
        return self.actual_rows * self.actual_loops

    @property
    def total_actual_time(self) -> float:
        return self.actual_total_time * self.actual_loops

    @property
    def row_estimation_ratio(self) -> float:
        if self.plan_rows == 0:
            return float("inf") if self.actual_rows else 1.0
        return self.actual_rows / self.plan_rows

    @property
    def buffer_accesses(self) -> int:
        return (
            self.shared_hit_blocks
            + self.shared_read_blocks
            + self.shared_dirtied_blocks
            + self.shared_written_blocks
        )

    @classmethod
    def from_postgres_json(cls, data: dict[str, Any]) -> "PlanMetrics":
        """Convert one PostgreSQL JSON plan node into a metrics object."""
        children = [
            cls.from_postgres_json(child)
            for child in data.get("Plans", [])
        ]

        return cls(
            node_type=data.get("Node Type", "Unknown"),
            startup_cost=float(data.get("Startup Cost", 0)),
            total_cost=float(data.get("Total Cost", 0)),
            plan_rows=float(data.get("Plan Rows", 0)),
            actual_startup_time=float(data.get("Actual Startup Time", 0)),
            actual_total_time=float(data.get("Actual Total Time", 0)),
            actual_rows=float(data.get("Actual Rows", 0)),
            actual_loops=int(data.get("Actual Loops", 0)),
            shared_hit_blocks=int(data.get("Shared Hit Blocks", 0)),
            shared_read_blocks=int(data.get("Shared Read Blocks", 0)),
            shared_dirtied_blocks=int(data.get("Shared Dirtied Blocks", 0)),
            shared_written_blocks=int(data.get("Shared Written Blocks", 0)),
            temp_read_blocks=int(data.get("Temp Read Blocks", 0)),
            temp_written_blocks=int(data.get("Temp Written Blocks", 0)),
            index_name=data.get("Index Name"),
            relation_name=data.get("Relation Name"),
            children=children,
        )


@dataclass
class QueryAnalysis:
    query_name: str
    execution_time_ms: float
    planning_time_ms: float
    root: PlanMetrics
    planning_buffers: dict[str, int] = field(default_factory=dict)

    @classmethod
    def from_postgres_json(
        cls,
        query_name: str,
        document: list[dict[str, Any]],
    ) -> "QueryAnalysis":
        if not document or "Plan" not in document[0]:
            raise ValueError("Invalid PostgreSQL EXPLAIN JSON document")

        result = document[0]

        return cls(
            query_name=query_name,
            execution_time_ms=float(result.get("Execution Time", 0)),
            planning_time_ms=float(result.get("Planning Time", 0)),
            root=PlanMetrics.from_postgres_json(result["Plan"]),
            planning_buffers=result.get("Planning", {}).get("Buffers", {}),
        )


class PlanAnalyzer:
    """Analyze estimated versus observed execution characteristics."""

    def __init__(
        self,
        row_error_threshold: float = 10.0,
        slow_query_threshold_ms: float = 100.0,
    ):
        if row_error_threshold <= 1:
            raise ValueError("Row error threshold must exceed 1")

        if slow_query_threshold_ms < 0:
            raise ValueError("Execution threshold cannot be negative")

        self.row_error_threshold = row_error_threshold
        self.slow_query_threshold_ms = slow_query_threshold_ms

    def walk(self, node: PlanMetrics):
        yield node
        for child in node.children:
            yield from self.walk(child)

    def diagnose(self, analysis: QueryAnalysis) -> list[str]:
        findings = []

        if analysis.execution_time_ms > self.slow_query_threshold_ms:
            findings.append(
                f"High execution time: {analysis.execution_time_ms:.3f} ms"
            )

        for node in self.walk(analysis.root):
            ratio = node.row_estimation_ratio

            if ratio >= self.row_error_threshold or (
                ratio > 0 and ratio <= 1 / self.row_error_threshold
            ):
                findings.append(
                    f"Cardinality estimation issue at {node.node_type}: "
                    f"estimated={node.plan_rows:g}, "
                    f"actual={node.actual_rows:g}, "
                    f"ratio={ratio:.2f}"
                )

            if node.node_type == PlanType.SEQ_SCAN.value:
                findings.append(
                    f"Sequential scan on {node.relation_name or 'unknown relation'}; "
                    "check selectivity, table size, and available indexes."
                )

            if node.node_type == PlanType.SORT.value:
                if node.temp_written_blocks > 0:
                    findings.append(
                        "Sort operation wrote temporary blocks; "
                        "investigate memory pressure and work_mem."
                    )

            if node.shared_read_blocks > 0:
                findings.append(
                    f"{node.node_type} read {node.shared_read_blocks} "
                    "shared blocks from storage."
                )

            if node.temp_read_blocks or node.temp_written_blocks:
                findings.append(
                    f"Temporary I/O: read={node.temp_read_blocks}, "
                    f"written={node.temp_written_blocks} blocks."
                )

        if not findings:
            findings.append("No configured performance warning detected.")

        return findings

    def report(self, analysis: QueryAnalysis) -> None:
        print(f"\nQUERY: {analysis.query_name}")
        print("-" * 72)
        print(f"Planning time : {analysis.planning_time_ms:.3f} ms")
        print(f"Execution time: {analysis.execution_time_ms:.3f} ms")

        print("\nEXECUTION PLAN")

        for node in self.walk(analysis.root):
            ratio = node.row_estimation_ratio

            print(f"\nNode          : {node.node_type}")
            print(f"Relation      : {node.relation_name or 'N/A'}")
            print(f"Index         : {node.index_name or 'N/A'}")
            print(f"Estimated rows: {node.plan_rows:g}")
            print(f"Actual rows   : {node.actual_rows:g}")
            print(f"Loops         : {node.actual_loops}")
            print(f"Rows across loops: {node.total_actual_rows:g}")
            print(f"Actual time   : {node.actual_total_time:.3f} ms")
            print(f"Estimate ratio: {ratio:.3f}")
            print(f"Shared hits   : {node.shared_hit_blocks}")
            print(f"Shared reads  : {node.shared_read_blocks}")

        print("\nDIAGNOSTICS")

        for finding in self.diagnose(analysis):
            print(f"- {finding}")


class Benchmark:
    """Compare repeated query measurements without hiding variability."""

    @staticmethod
    def summarize(samples: list[float]) -> dict[str, float]:
        if not samples:
            raise ValueError("At least one timing sample is required")

        if any(value < 0 for value in samples):
            raise ValueError("Execution times cannot be negative")

        ordered = sorted(samples)

        return {
            "minimum_ms": min(ordered),
            "maximum_ms": max(ordered),
            "mean_ms": statistics.mean(ordered),
            "median_ms": statistics.median(ordered),
            "p95_ms": ordered[min(
                len(ordered) - 1,
                int(0.95 * (len(ordered) - 1))
            )],
            "standard_deviation_ms": (
                statistics.stdev(ordered) if len(ordered) > 1 else 0.0
            ),
        }

    @staticmethod
    def compare(
        before: list[float],
        after: list[float],
    ) -> dict[str, float]:
        old = Benchmark.summarize(before)
        new = Benchmark.summarize(after)

        improvement = (
            (old["median_ms"] - new["median_ms"])
            / old["median_ms"] * 100
            if old["median_ms"] > 0 else 0.0
        )

        return {
            "before_median_ms": old["median_ms"],
            "after_median_ms": new["median_ms"],
            "improvement_percent": improvement,
        }


def load_plan(path: Path) -> QueryAnalysis:
    """Read an EXPLAIN (ANALYZE, FORMAT JSON) output file."""
    try:
        with path.open("r", encoding="utf-8") as file:
            document = json.load(file)
    except FileNotFoundError as exc:
        raise FileNotFoundError(f"Plan file not found: {path}") from exc
    except json.JSONDecodeError as exc:
        raise ValueError("Plan file contains invalid JSON") from exc

    return QueryAnalysis.from_postgres_json(
        path.stem,
        document,
    )


def sample_plan() -> QueryAnalysis:
    """Representative PostgreSQL execution plan."""
    document = [{
        "Planning Time": 0.421,
        "Execution Time": 2.846,
        "Plan": {
            "Node Type": "Index Scan",
            "Relation Name": "orders",
            "Index Name": "idx_orders_customer",
            "Startup Cost": 0.42,
            "Total Cost": 120.50,
            "Plan Rows": 100,
            "Actual Startup Time": 0.030,
            "Actual Total Time": 2.700,
            "Actual Rows": 850,
            "Actual Loops": 1,
            "Shared Hit Blocks": 32,
            "Shared Read Blocks": 5,
            "Plans": [{
                "Node Type": "Seq Scan",
                "Relation Name": "customers",
                "Startup Cost": 0,
                "Total Cost": 20,
                "Plan Rows": 1000,
                "Actual Startup Time": 0.010,
                "Actual Total Time": 0.500,
                "Actual Rows": 1000,
                "Actual Loops": 1,
                "Shared Hit Blocks": 12,
                "Shared Read Blocks": 0,
            }],
        },
    }]

    return QueryAnalysis.from_postgres_json(
        "customer_order_analysis",
        document,
    )


def main() -> None:
    print("=" * 72)
    print("POSTGRESQL EXPLAIN ANALYZE PERFORMANCE ANALYZER")
    print("=" * 72)

    analyzer = PlanAnalyzer(
        row_error_threshold=10,
        slow_query_threshold_ms=100,
    )

    analysis = sample_plan()
    analyzer.report(analysis)

    print("\nBENCHMARK COMPARISON")
    before = [18.2, 17.8, 19.1, 18.5, 18.0]
    after = [4.2, 4.0, 4.5, 4.1, 4.3]

    comparison = Benchmark.compare(before, after)

    for metric, value in comparison.items():
        print(f"{metric}: {value:.2f}")

    print("\nLOADING EXTERNAL PLAN")

    example_path = Path("explain_plan.json")

    if example_path.exists():
        external = load_plan(example_path)
        analyzer.report(external)
    else:
        print("No external plan supplied; sample analysis completed.")

    # Validate important analytical properties.
    assert analysis.execution_time_ms > 0
    assert analysis.root.node_type == "Index Scan"
    assert analysis.root.actual_rows == 850
    assert len(analyzer.diagnose(analysis)) > 0
    assert comparison["improvement_percent"] > 0

    print("\nAll validation checks passed.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError, TypeError) as error:
        print(f"Analysis failed: {error}")
        raise SystemExit(1)
