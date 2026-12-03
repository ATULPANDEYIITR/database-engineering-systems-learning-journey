#!/usr/bin/env python3
"""
Index Optimization: Selectivity, Composite Indexes and Covering Indexes.

A self-contained index-design and query-optimization simulator.
Python 3.10+
Uses only the Python standard library.
"""

from __future__ import annotations

import logging
import random
from dataclasses import dataclass, field
from enum import Enum
from typing import Optional, Iterable


logging.basicConfig(
    level=logging.INFO,
    format="%(levelname)s: %(message)s"
)
logger = logging.getLogger("index_optimizer")


# ============================================================
# 1. DOMAIN TYPES
# ============================================================

class PredicateType(Enum):
    EQUALITY = "equality"
    RANGE = "range"


class IndexType(Enum):
    BTREE = "btree"
    HASH = "hash"


@dataclass(frozen=True)
class ColumnStats:
    name: str
    distinct_values: int
    null_fraction: float = 0.0
    correlation: float = 0.0

    def __post_init__(self):
        if self.distinct_values < 1:
            raise ValueError("Distinct values must be positive.")
        if not 0 <= self.null_fraction <= 1:
            raise ValueError("Invalid null fraction.")
        if not -1 <= self.correlation <= 1:
            raise ValueError("Correlation must be between -1 and 1.")

    def equality_selectivity(self, row_count: int) -> float:
        non_null = 1.0 - self.null_fraction
        return min(1.0, non_null / self.distinct_values)

    def range_selectivity(self, fraction: float = 0.10) -> float:
        if not 0 < fraction <= 1:
            raise ValueError("Range fraction must be in (0, 1].")
        return fraction


@dataclass(frozen=True)
class Predicate:
    column: str
    predicate_type: PredicateType
    range_fraction: float = 0.10


@dataclass
class Query:
    query_id: str
    predicates: list[Predicate]
    projected_columns: set[str]
    order_by: list[str] = field(default_factory=list)
    frequency: int = 1


@dataclass
class IndexDefinition:
    name: str
    key_columns: tuple[str, ...]
    included_columns: tuple[str, ...] = ()
    index_type: IndexType = IndexType.BTREE
    estimated_size_bytes: int = 0

    def __post_init__(self):
        if not self.key_columns:
            raise ValueError("An index requires at least one key column.")
        if len(set(self.key_columns)) != len(self.key_columns):
            raise ValueError("Duplicate index key columns.")
        if set(self.key_columns) & set(self.included_columns):
            raise ValueError("Included columns must not duplicate key columns.")


@dataclass
class Table:
    name: str
    row_count: int
    columns: dict[str, ColumnStats]
    indexes: list[IndexDefinition] = field(default_factory=list)

    def __post_init__(self):
        if self.row_count < 1:
            raise ValueError("Table must contain at least one row.")

    def validate_column(self, column: str):
        if column not in self.columns:
            raise ValueError(f"Unknown column: {column}")


# ============================================================
# 2. SELECTIVITY ESTIMATION
# ============================================================

class SelectivityEstimator:

    @staticmethod
    def estimate(table: Table, query: Query) -> float:
        """
        Estimate predicate selectivity using an independence
        assumption. This is a simplified statistical model.
        """
        selectivity = 1.0

        for predicate in query.predicates:
            table.validate_column(predicate.column)
            stats = table.columns[predicate.column]

            if predicate.predicate_type == PredicateType.EQUALITY:
                factor = stats.equality_selectivity(table.row_count)
            else:
                factor = stats.range_selectivity(
                    predicate.range_fraction
                )

            selectivity *= factor

        return max(0.0, min(1.0, selectivity))

    @staticmethod
    def estimated_rows(table: Table, query: Query) -> float:
        return table.row_count * SelectivityEstimator.estimate(
            table, query
        )


# ============================================================
# 3. INDEX DESIGN AND QUERY MATCHING
# ============================================================

class IndexOptimizer:

    def __init__(self, table: Table):
        self.table = table

    def validate_query(self, query: Query):
        if query.frequency < 1:
            raise ValueError("Query frequency must be positive.")

        for predicate in query.predicates:
            self.table.validate_column(predicate.column)

        for column in query.projected_columns | set(query.order_by):
            self.table.validate_column(column)

    @staticmethod
    def _leading_prefix_length(
        index: IndexDefinition,
        query: Query
    ) -> int:
        """
        B-tree matching follows leftmost-prefix rules.

        Equality predicates can continue the prefix.
        A range predicate can be used as the final
        effective search key.
        """
        predicates = {
            p.column: p for p in query.predicates
        }

        matched = 0

        for column in index.key_columns:
            predicate = predicates.get(column)

            if predicate is None:
                break

            matched += 1

            if predicate.predicate_type == PredicateType.RANGE:
                break

        return matched

    def evaluate(
        self,
        query: Query,
        index: IndexDefinition
    ) -> dict:
        self.validate_query(query)

        matched = self._leading_prefix_length(index, query)

        if matched == 0:
            return {
                "index": index.name,
                "usable": False,
                "reason": "No usable leading index column.",
                "score": 0.0
            }

        matched_columns = index.key_columns[:matched]

        predicates = {
            p.column: p for p in query.predicates
        }

        selectivity = 1.0

        for column in matched_columns:
            predicate = predicates[column]
            stats = self.table.columns[column]

            if predicate.predicate_type == PredicateType.EQUALITY:
                selectivity *= stats.equality_selectivity(
                    self.table.row_count
                )
            else:
                selectivity *= stats.range_selectivity(
                    predicate.range_fraction
                )

        estimated_rows = self.table.row_count * selectivity

        available_columns = (
            set(index.key_columns)
            | set(index.included_columns)
        )

        covering = query.projected_columns.issubset(
            available_columns
        )

        order_covered = (
            query.order_by
            == list(index.key_columns[matched:])
            if query.order_by
            else True
        )

        # Simplified comparative cost model.
        # This is not a replacement for a database query planner.
        scan_cost = float(self.table.row_count)

        seek_cost = (
            1.0
            + 3.0 * len(index.key_columns)
            + estimated_rows * (0.15 if covering else 1.0)
        )

        if not order_covered:
            seek_cost += estimated_rows * 0.5

        if not covering:
            seek_cost += estimated_rows * 0.25

        score = max(
            0.0,
            min(100.0, (1 - seek_cost / scan_cost) * 100)
        )

        return {
            "index": index.name,
            "usable": True,
            "matched_prefix": matched_columns,
            "selectivity": selectivity,
            "estimated_rows": estimated_rows,
            "covering": covering,
            "order_covered": order_covered,
            "estimated_cost": round(seek_cost, 2),
            "table_scan_cost": round(scan_cost, 2),
            "score": round(score, 2)
        }

    def recommend(
        self,
        query: Query
    ) -> list[dict]:
        results = [
            self.evaluate(query, index)
            for index in self.table.indexes
        ]

        return sorted(
            results,
            key=lambda item: (
                item["usable"],
                item["score"]
            ),
            reverse=True
        )

    def suggest_composite_index(
        self,
        query: Query
    ) -> IndexDefinition:
        """
        Equality columns first, followed by a range column.
        Projection-only columns become included columns.
        """
        equalities = [
            p.column
            for p in query.predicates
            if p.predicate_type == PredicateType.EQUALITY
        ]

        ranges = [
            p.column
            for p in query.predicates
            if p.predicate_type == PredicateType.RANGE
        ]

        keys = list(dict.fromkeys(equalities + ranges))

        if not keys:
            raise ValueError("No searchable predicates available.")

        included = sorted(
            query.projected_columns - set(keys)
        )

        return IndexDefinition(
            name=f"idx_suggested_{self.table.name}",
            key_columns=tuple(keys),
            included_columns=tuple(included)
        )


# ============================================================
# 4. INDEX MAINTENANCE AND WORKLOAD ANALYSIS
# ============================================================

@dataclass
class WorkloadResult:
    query_id: str
    estimated_rows: float
    recommended_index: Optional[str]
    score: float


class WorkloadAnalyzer:

    def __init__(self, optimizer: IndexOptimizer):
        self.optimizer = optimizer

    def analyze(
        self,
        queries: Iterable[Query]
    ) -> list[WorkloadResult]:
        results = []

        for query in queries:
            recommendations = self.optimizer.recommend(query)

            best = next(
                (
                    item for item in recommendations
                    if item["usable"]
                ),
                None
            )

            estimated_rows = SelectivityEstimator.estimated_rows(
                self.optimizer.table,
                query
            )

            results.append(
                WorkloadResult(
                    query_id=query.query_id,
                    estimated_rows=estimated_rows,
                    recommended_index=(
                        best["index"] if best else None
                    ),
                    score=best["score"] if best else 0.0
                )
            )

        return results


class IndexMaintenance:

    def __init__(self, table: Table):
        self.table = table

    def add_index(self, index: IndexDefinition):
        existing_names = {
            item.name for item in self.table.indexes
        }

        if index.name in existing_names:
            raise ValueError("Index name already exists.")

        for column in (
            index.key_columns + index.included_columns
        ):
            self.table.validate_column(column)

        self.table.indexes.append(index)
        logger.info("Created index %s", index.name)

    def drop_index(self, index_name: str):
        original = len(self.table.indexes)

        self.table.indexes = [
            index for index in self.table.indexes
            if index.name != index_name
        ]

        if len(self.table.indexes) == original:
            raise ValueError("Index does not exist.")

        logger.info("Dropped index %s", index_name)


# ============================================================
# 5. REALISTIC DATABASE SCENARIO
# ============================================================

def build_order_table() -> Table:
    columns = {
        "order_id": ColumnStats("order_id", 1_000_000),
        "tenant_id": ColumnStats("tenant_id", 500),
        "customer_id": ColumnStats("customer_id", 100_000),
        "status": ColumnStats("status", 5),
        "created_at": ColumnStats("created_at", 3650),
        "total_amount": ColumnStats("total_amount", 50_000),
        "region": ColumnStats("region", 20),
        "payment_method": ColumnStats("payment_method", 4)
    }

    return Table(
        name="orders",
        row_count=1_000_000,
        columns=columns
    )


def demonstrate():
    table = build_order_table()

    maintenance = IndexMaintenance(table)

    maintenance.add_index(
        IndexDefinition(
            name="idx_orders_tenant_status_created",
            key_columns=(
                "tenant_id",
                "status",
                "created_at"
            ),
            included_columns=(
                "customer_id",
                "total_amount"
            ),
            estimated_size_bytes=48_000_000
        )
    )

    maintenance.add_index(
        IndexDefinition(
            name="idx_orders_customer",
            key_columns=("customer_id",)
        )
    )

    maintenance.add_index(
        IndexDefinition(
            name="idx_orders_status",
            key_columns=("status",)
        )
    )

    queries = [
        Query(
            query_id="Q1",
            predicates=[
                Predicate("tenant_id", PredicateType.EQUALITY),
                Predicate("status", PredicateType.EQUALITY),
                Predicate(
                    "created_at",
                    PredicateType.RANGE,
                    0.05
                )
            ],
            projected_columns={
                "customer_id",
                "total_amount",
                "created_at"
            },
            order_by=["created_at"],
            frequency=500
        ),
        Query(
            query_id="Q2",
            predicates=[
                Predicate("customer_id", PredicateType.EQUALITY)
            ],
            projected_columns={
                "order_id",
                "total_amount"
            },
            frequency=100
        ),
        Query(
            query_id="Q3",
            predicates=[
                Predicate("status", PredicateType.EQUALITY)
            ],
            projected_columns={
                "order_id",
                "total_amount",
                "created_at"
            },
            frequency=20
        ),
        Query(
            query_id="Q4",
            predicates=[
                Predicate(
                    "created_at",
                    PredicateType.RANGE,
                    0.01
                )
            ],
            projected_columns={
                "order_id",
                "total_amount"
            },
            frequency=50
        )
    ]

    optimizer = IndexOptimizer(table)

    print("\nINDEX OPTIMIZATION REPORT")
    print("=" * 65)

    for query in queries:
        print(f"\nQuery: {query.query_id}")
        print(
            "Estimated selectivity:",
            f"{SelectivityEstimator.estimate(table, query):.6f}"
        )
        print(
            "Estimated matching rows:",
            f"{SelectivityEstimator.estimated_rows(table, query):,.0f}"
        )

        recommendations = optimizer.recommend(query)

        if not recommendations:
            print("No existing indexes.")
            continue

        for result in recommendations:
            print(
                f"  {result['index']}: "
                f"usable={result['usable']}, "
                f"score={result['score']}"
            )

            if result["usable"]:
                print(
                    f"    Covering: {result['covering']}, "
                    f"Estimated rows: "
                    f"{result['estimated_rows']:.0f}, "
                    f"Cost: {result['estimated_cost']}"
                )

    print("\nWORKLOAD ANALYSIS")
    print("=" * 65)

    analyzer = WorkloadAnalyzer(optimizer)

    for result in analyzer.analyze(queries):
        print(
            f"{result.query_id}: "
            f"rows={result.estimated_rows:.0f}, "
            f"index={result.recommended_index}, "
            f"score={result.score:.2f}"
        )

    print("\nSUGGESTED INDEX FOR Q4")
    suggested = optimizer.suggest_composite_index(queries[3])

    print(suggested)

    print("\nINDEX MAINTENANCE")
    print("=" * 65)

    try:
        maintenance.add_index(
            IndexDefinition(
                name="idx_orders_status",
                key_columns=("status",)
            )
        )
    except ValueError as error:
        logger.warning("Expected validation error: %s", error)

    # Demonstrate deterministic selectivity.
    assert SelectivityEstimator.estimate(
        table, queries[0]
    ) > 0

    assert len(table.indexes) == 3

    print("\nAll validation checks passed.")


# ============================================================
# 6. DISTRIBUTION AND PERFORMANCE EXPERIMENT
# ============================================================

def simulate_selectivity(
    row_count: int = 100_000,
    distinct_values: int = 1000,
    samples: int = 10_000
):
    """
    Demonstrate the difference between theoretical
    selectivity and observed frequency in generated data.
    """
    if row_count < 1 or distinct_values < 1:
        raise ValueError("Invalid distribution parameters.")

    random.seed(42)

    values = [
        random.randrange(distinct_values)
        for _ in range(row_count)
    ]

    counts: dict[int, int] = {}

    for value in values:
        counts[value] = counts.get(value, 0) + 1

    theoretical = 1 / distinct_values

    observed = counts.get(0, 0) / row_count

    print("\nDISTRIBUTION EXPERIMENT")
    print(f"Rows: {row_count}")
    print(f"Distinct values: {distinct_values}")
    print(f"Samples requested: {samples}")
    print(f"Theoretical selectivity: {theoretical:.6f}")
    print(f"Observed selectivity: {observed:.6f}")

    return counts


# ============================================================
# 7. EXECUTION
# ============================================================

if __name__ == "__main__":
    try:
        demonstrate()
        simulate_selectivity()
    except (ValueError, KeyError, TypeError) as error:
        logger.exception("Execution failed: %s", error)
        raise
