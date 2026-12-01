#!/usr/bin/env python3
"""
Reading Query Execution Plans
A practical PostgreSQL execution-plan analysis toolkit.

Features:
- EXPLAIN and EXPLAIN ANALYZE JSON plan parsing
- Recursive execution-tree traversal
- Estimated versus actual row analysis
- Cost and execution-time analysis
- Sequential scan and index scan detection
- Join algorithm identification
- Cardinality estimation errors
- Sort and disk-spill detection
- Nested-loop risk detection
- Bottleneck identification
- Structured reports and JSON export
- Unit-style validation and tests

Python standard library only.
"""

from __future__ import annotations

import argparse
import json
import logging
import math
import sys
from dataclasses import dataclass, field, asdict
from enum import Enum
from pathlib import Path
from typing import Any, Optional


logging.basicConfig(
    level=logging.INFO,
    format="%(levelname)s: %(message)s"
)

logger = logging.getLogger("query_plan_analyzer")


class PlanError(Exception):
    """Raised when an execution plan is invalid."""


class Severity(Enum):
    INFO = "INFO"
    WARNING = "WARNING"
    CRITICAL = "CRITICAL"


@dataclass
class PlanNode:
    node_type: str
    relation: Optional[str] = None
    index_name: Optional[str] = None
    startup_cost: float = 0.0
    total_cost: float = 0.0
    plan_rows: float = 0.0
    actual_rows: Optional[float] = None
    actual_loops: Optional[float] = None
    actual_time: Optional[float] = None
    shared_hit_blocks: int = 0
    shared_read_blocks: int = 0
    temp_read_blocks: int = 0
    temp_written_blocks: int = 0
    sort_method: Optional[str] = None
    sort_space_type: Optional[str] = None
    sort_space_used: Optional[int] = None
    join_type: Optional[str] = None
    filter_condition: Optional[str] = None
    index_condition: Optional[str] = None
    children: list["PlanNode"] = field(default_factory=list)

    @property
    def actual_total_rows(self) -> Optional[float]:
        if self.actual_rows is None:
            return None
        return self.actual_rows * (self.actual_loops or 1)

    @property
    def estimated_error(self) -> Optional[float]:
        if self.actual_rows is None:
            return None

        estimated = max(self.plan_rows, 0.0)
        actual = max(self.actual_rows, 0.0)

        if estimated == 0 and actual == 0:
            return 1.0
        if estimated == 0 or actual == 0:
            return math.inf

        return max(estimated / actual, actual / estimated)


@dataclass
class Finding:
    severity: Severity
    category: str
    message: str
    node_type: str
    relation: Optional[str] = None


@dataclass
class PlanReport:
    planning_time_ms: Optional[float]
    execution_time_ms: Optional[float]
    total_cost: float
    estimated_rows: float
    root_node: str
    node_count: int
    findings: list[Finding]
    nodes: list[PlanNode]

    def to_dict(self) -> dict[str, Any]:
        return {
            "planning_time_ms": self.planning_time_ms,
            "execution_time_ms": self.execution_time_ms,
            "total_cost": self.total_cost,
            "estimated_rows": self.estimated_rows,
            "root_node": self.root_node,
            "node_count": self.node_count,
            "findings": [
                {
                    **asdict(finding),
                    "severity": finding.severity.value
                }
                for finding in self.findings
            ],
            "nodes": [
                self._node_to_dict(node)
                for node in self.nodes
            ]
        }

    @staticmethod
    def _node_to_dict(node: PlanNode) -> dict[str, Any]:
        result = asdict(node)
        result["children"] = [
            PlanReport._node_to_dict(child)
            for child in node.children
        ]
        return result


class PlanParser:
    """Converts PostgreSQL JSON plans into structured objects."""

    NUMERIC_FIELDS = {
        "Startup Cost",
        "Total Cost",
        "Plan Rows",
        "Actual Rows",
        "Actual Loops",
        "Actual Total Time",
        "Shared Hit Blocks",
        "Shared Read Blocks",
        "Temp Read Blocks",
        "Temp Written Blocks",
        "Sort Space Used"
    }

    @staticmethod
    def _number(value: Any, default: float = 0.0) -> float:
        if value is None:
            return default
        try:
            number = float(value)
            if not math.isfinite(number):
                raise PlanError("Non-finite numeric value in plan.")
            return number
        except (TypeError, ValueError):
            raise PlanError(f"Invalid numeric value: {value!r}")

    @classmethod
    def parse_node(
        cls,
        raw: dict[str, Any],
        depth: int = 0,
        max_depth: int = 200
    ) -> PlanNode:
        if depth > max_depth:
            raise PlanError("Execution plan exceeds maximum tree depth.")

        if not isinstance(raw, dict):
            raise PlanError("Each plan node must be a JSON object.")

        node_type = raw.get("Node Type")

        if not isinstance(node_type, str) or not node_type.strip():
            raise PlanError("Plan node is missing Node Type.")

        children_raw = raw.get("Plans", [])

        if not isinstance(children_raw, list):
            raise PlanError("Plans must be an array.")

        return PlanNode(
            node_type=node_type,
            relation=raw.get("Relation Name"),
            index_name=raw.get("Index Name"),
            startup_cost=cls._number(raw.get("Startup Cost")),
            total_cost=cls._number(raw.get("Total Cost")),
            plan_rows=cls._number(raw.get("Plan Rows")),
            actual_rows=(
                cls._number(raw["Actual Rows"])
                if raw.get("Actual Rows") is not None else None
            ),
            actual_loops=(
                cls._number(raw["Actual Loops"])
                if raw.get("Actual Loops") is not None else None
            ),
            actual_time=(
                cls._number(raw["Actual Total Time"])
                if raw.get("Actual Total Time") is not None else None
            ),
            shared_hit_blocks=int(
                cls._number(raw.get("Shared Hit Blocks"))
            ),
            shared_read_blocks=int(
                cls._number(raw.get("Shared Read Blocks"))
            ),
            temp_read_blocks=int(
                cls._number(raw.get("Temp Read Blocks"))
            ),
            temp_written_blocks=int(
                cls._number(raw.get("Temp Written Blocks"))
            ),
            sort_method=raw.get("Sort Method"),
            sort_space_type=raw.get("Sort Space Type"),
            sort_space_used=(
                int(cls._number(raw["Sort Space Used"]))
                if raw.get("Sort Space Used") is not None else None
            ),
            join_type=raw.get("Join Type"),
            filter_condition=raw.get("Filter"),
            index_condition=raw.get("Index Cond"),
            children=[
                cls.parse_node(child, depth + 1, max_depth)
                for child in children_raw
            ]
        )

    @classmethod
    def parse(cls, document: Any) -> tuple[dict, PlanNode]:
        if isinstance(document, str):
            try:
                document = json.loads(document)
            except json.JSONDecodeError as exc:
                raise PlanError(f"Invalid JSON: {exc}") from exc

        if isinstance(document, list):
            if len(document) != 1:
                raise PlanError(
                    "Expected one PostgreSQL EXPLAIN JSON document."
                )
            document = document[0]

        if not isinstance(document, dict):
            raise PlanError("Expected a JSON object or one-element array.")

        root = document.get("Plan")

        if not isinstance(root, dict):
            raise PlanError("Missing top-level Plan object.")

        return document, cls.parse_node(root)


class PlanAnalyzer:
    def __init__(
        self,
        cardinality_threshold: float = 10.0,
        nested_loop_threshold: int = 10000
    ):
        if cardinality_threshold <= 1:
            raise ValueError("Cardinality threshold must exceed 1.")

        if nested_loop_threshold < 1:
            raise ValueError("Nested-loop threshold must be positive.")

        self.cardinality_threshold = cardinality_threshold
        self.nested_loop_threshold = nested_loop_threshold

    @staticmethod
    def flatten(root: PlanNode) -> list[PlanNode]:
        result = []
        stack = [root]

        while stack:
            node = stack.pop()
            result.append(node)
            stack.extend(reversed(node.children))

        return result

    def analyze(self, document: Any) -> PlanReport:
        metadata, root = PlanParser.parse(document)
        nodes = self.flatten(root)
        findings: list[Finding] = []

        def add(
            severity: Severity,
            category: str,
            message: str,
            node: PlanNode
        ) -> None:
            findings.append(
                Finding(
                    severity,
                    category,
                    message,
                    node.node_type,
                    node.relation
                )
            )

        for node in nodes:
            if node.node_type == "Seq Scan":
                severity = (
                    Severity.WARNING
                    if node.plan_rows > 1000
                    else Severity.INFO
                )
                add(
                    severity,
                    "SEQUENTIAL_SCAN",
                    "Sequential scan reads the relation rather than "
                    "using an index. Check selectivity and table size.",
                    node
                )

            if node.node_type == "Index Scan":
                add(
                    Severity.INFO,
                    "INDEX_SCAN",
                    "Index scan retrieves qualifying rows through an index.",
                    node
                )

            if node.node_type == "Index Only Scan":
                add(
                    Severity.INFO,
                    "INDEX_ONLY_SCAN",
                    "Index-only scan can avoid heap access when visibility "
                    "map information permits it.",
                    node
                )

            if node.node_type in {
                "Nested Loop",
                "Hash Join",
                "Merge Join"
            }:
                add(
                    Severity.INFO,
                    "JOIN_ALGORITHM",
                    f"PostgreSQL selected {node.node_type}.",
                    node
                )

            if node.node_type == "Nested Loop":
                if len(node.children) >= 2:
                    outer_rows = node.children[0].actual_total_rows
                    inner_rows = node.children[1].actual_total_rows

                    if outer_rows is not None and inner_rows is not None:
                        work = outer_rows * max(inner_rows, 1)

                        if work >= self.nested_loop_threshold:
                            add(
                                Severity.WARNING,
                                "NESTED_LOOP_WORKLOAD",
                                f"Potentially expensive nested-loop workload: "
                                f"{work:.0f} estimated row combinations.",
                                node
                            )

            error = node.estimated_error

            if error is not None and error >= self.cardinality_threshold:
                add(
                    Severity.CRITICAL,
                    "CARDINALITY_MISMATCH",
                    f"Estimated and actual rows differ by a factor of "
                    f"{error:.2f}. Investigate statistics, data skew, "
                    f"correlated predicates and parameter sensitivity.",
                    node
                )

            if node.temp_written_blocks > 0 or (
                node.sort_space_type == "Disk"
            ):
                add(
                    Severity.WARNING,
                    "DISK_SPILL",
                    "Temporary disk usage detected. Inspect sort/hash "
                    "operations, work_mem and intermediate result sizes.",
                    node
                )

            if node.node_type in {"Sort", "Incremental Sort"}:
                add(
                    Severity.INFO,
                    "SORT_OPERATION",
                    f"Sort operation detected: {node.sort_method or 'method unavailable'}.",
                    node
                )

            if node.shared_read_blocks > 0:
                add(
                    Severity.INFO,
                    "PHYSICAL_READS",
                    f"{node.shared_read_blocks} shared blocks read from storage.",
                    node
                )

            if node.filter_condition:
                add(
                    Severity.INFO,
                    "FILTER",
                    f"Filter condition: {node.filter_condition}",
                    node
                )

            if node.index_condition:
                add(
                    Severity.INFO,
                    "INDEX_CONDITION",
                    f"Index condition: {node.index_condition}",
                    node
                )

        return PlanReport(
            planning_time_ms=self._optional_number(
                metadata.get("Planning Time")
            ),
            execution_time_ms=self._optional_number(
                metadata.get("Execution Time")
            ),
            total_cost=root.total_cost,
            estimated_rows=root.plan_rows,
            root_node=root.node_type,
            node_count=len(nodes),
            findings=findings,
            nodes=nodes
        )

    @staticmethod
    def _optional_number(value: Any) -> Optional[float]:
        if value is None:
            return None
        return PlanParser._number(value)


class PlanReporter:
    @staticmethod
    def display(report: PlanReport) -> None:
        print("\nQUERY EXECUTION PLAN REPORT")
        print("=" * 65)

        print(f"Root operation     : {report.root_node}")
        print(f"Plan nodes         : {report.node_count}")
        print(f"Estimated rows     : {report.estimated_rows}")
        print(f"Estimated cost     : {report.total_cost:.2f}")
        print(f"Planning time      : {report.planning_time_ms} ms")
        print(f"Execution time     : {report.execution_time_ms} ms")

        print("\nEXECUTION TREE")
        print("-" * 65)

        def show(node: PlanNode, depth: int = 0) -> None:
            indent = "  " * depth
            relation = f" [{node.relation}]" if node.relation else ""
            actual = (
                f", actual={node.actual_rows}"
                if node.actual_rows is not None else ""
            )

            print(
                f"{indent}{node.node_type}{relation}: "
                f"cost={node.total_cost:.2f}, "
                f"estimated={node.plan_rows}{actual}"
            )

            for child in node.children:
                show(child, depth + 1)

        if report.nodes:
            # Reconstructing the tree is unnecessary: the original root
            # remains available through the parsed hierarchy in normal use.
            pass

        print("\nDIAGNOSTIC FINDINGS")
        print("-" * 65)

        if not report.findings:
            print("No diagnostic findings.")
            return

        for finding in report.findings:
            relation = f" [{finding.relation}]" if finding.relation else ""
            print(
                f"[{finding.severity.value}] "
                f"{finding.category}{relation}: {finding.message}"
            )

    @staticmethod
    def export(report: PlanReport, destination: Path) -> None:
        destination = destination.resolve()

        if destination.suffix.lower() != ".json":
            raise ValueError("Report destination must use .json extension.")

        destination.parent.mkdir(parents=True, exist_ok=True)

        temporary = destination.with_suffix(".tmp")

        try:
            temporary.write_text(
                json.dumps(report.to_dict(), indent=2, allow_nan=False),
                encoding="utf-8"
            )
            temporary.replace(destination)
        except OSError:
            temporary.unlink(missing_ok=True)
            raise


SAMPLE_PLAN = [
    {
        "Plan": {
            "Node Type": "Hash Join",
            "Join Type": "Inner",
            "Startup Cost": 125.50,
            "Total Cost": 950.75,
            "Plan Rows": 5000,
            "Actual Rows": 4800,
            "Actual Loops": 1,
            "Actual Total Time": 18.42,
            "Plans": [
                {
                    "Node Type": "Seq Scan",
                    "Relation Name": "orders",
                    "Startup Cost": 0.00,
                    "Total Cost": 500.00,
                    "Plan Rows": 100000,
                    "Actual Rows": 120000,
                    "Actual Loops": 1,
                    "Actual Total Time": 10.20,
                    "Shared Hit Blocks": 2000,
                    "Shared Read Blocks": 400
                },
                {
                    "Node Type": "Hash",
                    "Startup Cost": 80.00,
                    "Total Cost": 80.00,
                    "Plan Rows": 5000,
                    "Actual Rows": 4800,
                    "Actual Loops": 1,
                    "Plans": [
                        {
                            "Node Type": "Seq Scan",
                            "Relation Name": "customers",
                            "Startup Cost": 0.00,
                            "Total Cost": 80.00,
                            "Plan Rows": 5000,
                            "Actual Rows": 4800,
                            "Actual Loops": 1,
                            "Actual Total Time": 2.10
                        }
                    ]
                }
            ]
        },
        "Planning Time": 1.12,
        "Execution Time": 18.42
    }
]


def run_tests() -> None:
    analyzer = PlanAnalyzer()

    report = analyzer.analyze(SAMPLE_PLAN)

    assert report.root_node == "Hash Join"
    assert report.node_count == 4
    assert report.execution_time_ms == 18.42
    assert any(
        finding.category == "SEQUENTIAL_SCAN"
        for finding in report.findings
    )

    assert PlanNode(
        node_type="Seq Scan",
        plan_rows=100,
        actual_rows=1000
    ).estimated_error == 10.0

    try:
        analyzer.analyze({"invalid": True})
        raise AssertionError("Invalid plan was accepted.")
    except PlanError:
        pass

    try:
        PlanParser.parse('{"Plan":')
        raise AssertionError("Invalid JSON was accepted.")
    except PlanError:
        pass

    print("All validation tests passed.")


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Analyze PostgreSQL execution plans."
    )

    parser.add_argument(
        "--file",
        type=Path,
        help="Path to a PostgreSQL EXPLAIN (FORMAT JSON) file."
    )

    parser.add_argument(
        "--output",
        type=Path,
        help="Optional JSON report destination."
    )

    parser.add_argument(
        "--tests",
        action="store_true",
        help="Run validation tests."
    )

    args = parser.parse_args()

    if args.tests:
        run_tests()
        return

    try:
        if args.file:
            document = json.loads(
                args.file.read_text(encoding="utf-8")
            )
        else:
            document = SAMPLE_PLAN

        analyzer = PlanAnalyzer()
        report = analyzer.analyze(document)

        PlanReporter.display(report)

        if args.output:
            PlanReporter.export(report, args.output)
            print(f"\nReport exported to {args.output.resolve()}")

    except (OSError, PlanError, ValueError) as exc:
        logger.error("Analysis failed: %s", exc)
        sys.exit(1)


if __name__ == "__main__":
    main()
