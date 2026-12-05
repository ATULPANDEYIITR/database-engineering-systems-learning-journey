#!/usr/bin/env python3
"""
Statistical foundations for database query optimization.

Topics:
- Histograms and frequency distributions
- Cardinality and distinct-value estimation
- Selectivity estimation
- Equi-width and equi-depth histograms
- Null fractions and most-common values
- Join cardinality estimation
- Statistics freshness
- Cost-based query planning
- Validation and statistical error measurement

Python 3.10+
Standard library only.
"""

from __future__ import annotations

import math
import random
import statistics
from collections import Counter
from dataclasses import dataclass, field
from enum import Enum
from typing import Any, Iterable, Optional


class HistogramType(Enum):
    EQUI_WIDTH = "equi_width"
    EQUI_DEPTH = "equi_depth"


@dataclass(frozen=True)
class HistogramBucket:
    lower: float
    upper: float
    frequency: int

    def __post_init__(self) -> None:
        if self.lower > self.upper:
            raise ValueError("Histogram lower bound exceeds upper bound.")
        if self.frequency < 0:
            raise ValueError("Frequency cannot be negative.")


@dataclass
class ColumnStatistics:
    column_name: str
    row_count: int
    null_count: int
    distinct_count: int
    minimum: Optional[float]
    maximum: Optional[float]
    histogram: list[HistogramBucket]
    most_common_values: dict[float, int] = field(default_factory=dict)
    analyzed_at_version: int = 0

    @property
    def null_fraction(self) -> float:
        if self.row_count == 0:
            return 0.0
        return self.null_count / self.row_count

    @property
    def non_null_count(self) -> int:
        return self.row_count - self.null_count

    def validate(self) -> None:
        if self.row_count < 0:
            raise ValueError("Negative row count.")
        if not 0 <= self.null_count <= self.row_count:
            raise ValueError("Invalid null count.")
        if not 0 <= self.distinct_count <= self.non_null_count:
            raise ValueError("Invalid distinct count.")
        if sum(b.frequency for b in self.histogram) != self.non_null_count:
            raise ValueError("Histogram frequencies do not match non-null rows.")
        if any(count <= 0 for count in self.most_common_values.values()):
            raise ValueError("Most-common frequencies must be positive.")


class StatisticsCollector:
    """Collects descriptive statistics from a column."""

    @staticmethod
    def collect(
        name: str,
        values: Iterable[Optional[float]],
        buckets: int = 5,
        histogram_type: HistogramType = HistogramType.EQUI_DEPTH,
        mcv_limit: int = 3,
        version: int = 1,
    ) -> ColumnStatistics:

        if buckets <= 0 or mcv_limit < 0:
            raise ValueError("Invalid histogram or MCV configuration.")

        data = list(values)
        null_count = sum(value is None for value in data)
        valid = sorted(float(value) for value in data if value is not None)

        frequencies = Counter(valid)
        distinct_count = len(frequencies)

        if not valid:
            result = ColumnStatistics(
                name, len(data), null_count, 0,
                None, None, [], {}, version
            )
            result.validate()
            return result

        if histogram_type == HistogramType.EQUI_WIDTH:
            histogram = StatisticsCollector._equal_width(valid, buckets)
        else:
            histogram = StatisticsCollector._equal_depth(valid, buckets)

        # MCV values are stored separately from the histogram.
        mcvs = dict(frequencies.most_common(mcv_limit))

        result = ColumnStatistics(
            name,
            len(data),
            null_count,
            distinct_count,
            min(valid),
            max(valid),
            histogram,
            mcvs,
            version,
        )
        result.validate()
        return result

    @staticmethod
    def _equal_width(
        values: list[float],
        bucket_count: int
    ) -> list[HistogramBucket]:

        minimum, maximum = values[0], values[-1]

        if minimum == maximum:
            return [HistogramBucket(minimum, maximum, len(values))]

        width = (maximum - minimum) / bucket_count
        counts = [0] * bucket_count

        for value in values:
            index = min(int((value - minimum) / width), bucket_count - 1)
            counts[index] += 1

        return [
            HistogramBucket(
                minimum + i * width,
                minimum + (i + 1) * width,
                counts[i],
            )
            for i in range(bucket_count)
            if counts[i] > 0
        ]

    @staticmethod
    def _equal_depth(
        values: list[float],
        bucket_count: int
    ) -> list[HistogramBucket]:

        result = []
        n = len(values)

        for i in range(bucket_count):
            start = i * n // bucket_count
            end = (i + 1) * n // bucket_count

            if start < end:
                section = values[start:end]
                result.append(
                    HistogramBucket(
                        section[0],
                        section[-1],
                        len(section),
                    )
                )

        return result


class CardinalityEstimator:
    """Estimates predicate and join cardinalities."""

    @staticmethod
    def equality(
        stats: ColumnStatistics,
        value: float
    ) -> float:

        if stats.row_count == 0 or stats.non_null_count == 0:
            return 0.0

        if value in stats.most_common_values:
            return float(stats.most_common_values[value])

        if stats.distinct_count == 0:
            return 0.0

        mcv_rows = sum(stats.most_common_values.values())
        remaining_rows = max(0, stats.non_null_count - mcv_rows)
        remaining_distinct = max(
            1,
            stats.distinct_count - len(stats.most_common_values)
        )

        return min(
            stats.row_count,
            remaining_rows / remaining_distinct,
        )

    @staticmethod
    def equality_selectivity(
        stats: ColumnStatistics,
        value: float
    ) -> float:
        if stats.row_count == 0:
            return 0.0
        return CardinalityEstimator.equality(stats, value) / stats.row_count

    @staticmethod
    def range_selectivity(
        stats: ColumnStatistics,
        lower: Optional[float] = None,
        upper: Optional[float] = None,
    ) -> float:

        if stats.row_count == 0 or stats.non_null_count == 0:
            return 0.0

        if lower is not None and upper is not None and lower > upper:
            raise ValueError("Lower bound exceeds upper bound.")

        total = 0.0

        for bucket in stats.histogram:
            if lower is not None and bucket.upper < lower:
                continue
            if upper is not None and bucket.lower > upper:
                continue

            lo = bucket.lower if lower is None else max(bucket.lower, lower)
            hi = bucket.upper if upper is None else min(bucket.upper, upper)

            if bucket.lower == bucket.upper:
                fraction = 1.0
            else:
                fraction = max(
                    0.0,
                    min(1.0, (hi - lo) / (bucket.upper - bucket.lower))
                )

            total += bucket.frequency * fraction

        return min(1.0, max(0.0, total / stats.row_count))

    @staticmethod
    def join(
        left_rows: int,
        right_rows: int,
        left_ndv: int,
        right_ndv: int,
    ) -> float:

        if min(left_rows, right_rows, left_ndv, right_ndv) < 0:
            raise ValueError("Cardinality inputs cannot be negative.")

        if left_ndv == 0 or right_ndv == 0:
            return 0.0

        return (
            left_rows * right_rows /
            max(left_ndv, right_ndv)
        )


@dataclass
class Relation:
    name: str
    row_count: int
    column_stats: dict[str, ColumnStatistics]

    def validate(self) -> None:
        if not self.name:
            raise ValueError("Relation name cannot be empty.")
        if self.row_count < 0:
            raise ValueError("Relation row count cannot be negative.")
        for name, stats in self.column_stats.items():
            if name != stats.column_name:
                raise ValueError("Column statistics key mismatch.")
            stats.validate()
            if stats.row_count != self.row_count:
                raise ValueError("Relation and column row counts differ.")


class PlanType(Enum):
    SEQUENTIAL_SCAN = "sequential_scan"
    INDEX_SCAN = "index_scan"
    HASH_JOIN = "hash_join"


@dataclass
class QueryPlan:
    plan_type: PlanType
    estimated_rows: float
    estimated_cost: float
    explanation: str


class QueryPlanner:
    """A simplified cost-based planner."""

    @staticmethod
    def choose_scan(
        relation: Relation,
        column: str,
        value: float,
        index_available: bool = True,
    ) -> QueryPlan:

        relation.validate()

        if column not in relation.column_stats:
            raise KeyError(f"Unknown column: {column}")

        stats = relation.column_stats[column]

        selectivity = CardinalityEstimator.equality_selectivity(
            stats, value
        )
        estimated_rows = relation.row_count * selectivity

        # Illustrative costs, not PostgreSQL's actual cost formulas.
        sequential_cost = relation.row_count * 1.0
        index_cost = 3.0 + estimated_rows * 4.0

        if index_available and index_cost < sequential_cost:
            return QueryPlan(
                PlanType.INDEX_SCAN,
                estimated_rows,
                index_cost,
                "Index scan has lower estimated cost.",
            )

        return QueryPlan(
            PlanType.SEQUENTIAL_SCAN,
            estimated_rows,
            sequential_cost,
            "Sequential scan has lower estimated cost.",
        )


class StatisticsCatalog:
    """Tracks table modifications and statistics freshness."""

    def __init__(self, analyze_threshold: int = 100) -> None:
        if analyze_threshold <= 0:
            raise ValueError("Threshold must be positive.")

        self.analyze_threshold = analyze_threshold
        self.table_versions: dict[str, int] = {}
        self.analyzed_versions: dict[str, int] = {}
        self.modifications: Counter[str] = Counter()

    def register(self, table: str) -> None:
        if not table:
            raise ValueError("Table name is required.")
        self.table_versions[table] = 1
        self.analyzed_versions[table] = 1

    def modify(self, table: str, count: int = 1) -> None:
        if table not in self.table_versions:
            raise KeyError(table)
        if count <= 0:
            raise ValueError("Modification count must be positive.")

        self.table_versions[table] += 1
        self.modifications[table] += count

    def needs_analyze(self, table: str) -> bool:
        if table not in self.table_versions:
            raise KeyError(table)

        return (
            self.modifications[table] >= self.analyze_threshold
        )

    def analyze(self, table: str) -> None:
        if table not in self.table_versions:
            raise KeyError(table)

        self.analyzed_versions[table] = self.table_versions[table]
        self.modifications[table] = 0

    def is_stale(self, table: str) -> bool:
        return (
            self.table_versions[table] !=
            self.analyzed_versions[table]
        )


def actual_equality_count(
    values: Iterable[Optional[float]],
    target: float,
) -> int:
    return sum(value == target for value in values)


def q_error(estimated: float, actual: float) -> float:
    """Symmetric multiplicative estimation error."""

    if estimated < 0 or actual < 0:
        raise ValueError("Cardinalities cannot be negative.")

    if estimated == 0 and actual == 0:
        return 1.0

    return max(estimated, actual) / max(
        min(estimated, actual), 1.0
    )


def demonstrate() -> None:
    random.seed(42)

    # A skewed workload with a frequent customer segment.
    customer_segments = (
        [1.0] * 500
        + [2.0] * 200
        + [3.0] * 100
        + [4.0] * 80
        + [5.0] * 60
        + [6.0 + random.randint(0, 93) for _ in range(60)]
    )

    customer_segments.extend([None] * 20)

    stats = StatisticsCollector.collect(
        "customer_segment",
        customer_segments,
        buckets=8,
        histogram_type=HistogramType.EQUI_DEPTH,
        mcv_limit=3,
    )

    print("DATABASE STATISTICS")
    print("=" * 65)
    print(f"Rows: {stats.row_count}")
    print(f"Non-null rows: {stats.non_null_count}")
    print(f"Distinct values: {stats.distinct_count}")
    print(f"Null fraction: {stats.null_fraction:.4f}")
    print(f"Minimum: {stats.minimum}")
    print(f"Maximum: {stats.maximum}")
    print(f"Most common values: {stats.most_common_values}")

    print("\nEQUI-DEPTH HISTOGRAM")
    for bucket in stats.histogram:
        print(
            f"[{bucket.lower:6.2f}, {bucket.upper:6.2f}] "
            f"frequency={bucket.frequency}"
        )

    target = 1.0
    estimated = CardinalityEstimator.equality(stats, target)
    actual = actual_equality_count(customer_segments, target)

    print("\nEQUALITY ESTIMATION")
    print(f"Predicate: customer_segment = {target}")
    print(f"Estimated rows: {estimated:.2f}")
    print(f"Actual rows: {actual}")
    print(f"Q-error: {q_error(estimated, actual):.4f}")

    selectivity = CardinalityEstimator.range_selectivity(
        stats, lower=2.0, upper=5.0
    )

    print("\nRANGE ESTIMATION")
    print("Predicate: customer_segment BETWEEN 2 AND 5")
    print(f"Estimated selectivity: {selectivity:.4f}")
    print(
        f"Estimated rows: {selectivity * stats.row_count:.2f}"
    )

    relation = Relation(
        "customers",
        stats.row_count,
        {"customer_segment": stats},
    )

    plan = QueryPlanner.choose_scan(
        relation,
        "customer_segment",
        1.0,
        index_available=True,
    )

    print("\nQUERY PLAN")
    print(f"Plan: {plan.plan_type.value}")
    print(f"Estimated rows: {plan.estimated_rows:.2f}")
    print(f"Estimated cost: {plan.estimated_cost:.2f}")
    print(plan.explanation)

    join_rows = CardinalityEstimator.join(
        left_rows=10000,
        right_rows=2000,
        left_ndv=500,
        right_ndv=100,
    )

    print("\nJOIN CARDINALITY")
    print(f"Estimated join rows: {join_rows:.2f}")

    catalog = StatisticsCatalog(analyze_threshold=100)
    catalog.register("customers")
    catalog.modify("customers", 150)

    print("\nSTATISTICS FRESHNESS")
    print(f"Needs ANALYZE: {catalog.needs_analyze('customers')}")
    print(f"Statistics stale: {catalog.is_stale('customers')}")

    catalog.analyze("customers")

    print(f"After ANALYZE: {catalog.is_stale('customers')}")

    # Validate important edge cases.
    empty_stats = StatisticsCollector.collect("empty", [])
    assert empty_stats.row_count == 0
    assert CardinalityEstimator.equality(empty_stats, 1) == 0
    assert CardinalityEstimator.range_selectivity(empty_stats) == 0

    all_null = StatisticsCollector.collect("nullable", [None, None])
    assert all_null.null_fraction == 1.0

    assert q_error(100, 100) == 1.0
    assert CardinalityEstimator.join(100, 100, 0, 10) == 0

    print("\nVALIDATION")
    print("All assertions passed.")


if __name__ == "__main__":
    try:
        demonstrate()
    except (ValueError, KeyError, ArithmeticError) as error:
        print(f"Execution failed: {error}")
        raise
