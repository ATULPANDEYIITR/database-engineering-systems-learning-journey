#!/usr/bin/env python3
"""
Query Optimization: Joins, Predicates, Subqueries and Rewrites

A self-contained relational query optimizer simulator.

Features:
- Relational tables and schemas
- Predicate validation and evaluation
- Predicate pushdown
- Projection pushdown
- Nested-loop and hash joins
- Join cardinality estimation
- Cost-based join ordering
- Subquery-to-join transformations
- EXISTS and IN semantics
- Query plan construction and inspection
- Execution statistics
- Optimization validation and regression tests

Python standard library only.
"""

from __future__ import annotations

import itertools
import json
import logging
import math
import random
import time
from collections import defaultdict
from dataclasses import dataclass, field
from enum import Enum
from typing import Any, Callable, Iterable, Optional, Sequence


logging.basicConfig(
    level=logging.INFO,
    format="%(levelname)s: %(message)s"
)
logger = logging.getLogger("query_optimizer")


# ============================================================
# 1. Domain types
# ============================================================

class OptimizationError(Exception):
    """Raised when a query cannot be optimized safely."""


class ExecutionError(Exception):
    """Raised when query execution fails."""


class JoinType(Enum):
    INNER = "INNER"
    LEFT = "LEFT"
    CROSS = "CROSS"


class Operator(Enum):
    EQ = "="
    NE = "!="
    GT = ">"
    GE = ">="
    LT = "<"
    LE = "<="
    IN = "IN"
    IS_NULL = "IS NULL"
    IS_NOT_NULL = "IS NOT NULL"


@dataclass(frozen=True)
class Column:
    name: str
    data_type: type
    nullable: bool = True


@dataclass
class Table:
    name: str
    columns: dict[str, Column]
    rows: list[dict[str, Any]]

    def __post_init__(self) -> None:
        if not self.name:
            raise ValueError("Table name cannot be empty")

        for row in self.rows:
            unknown = set(row) - set(self.columns)
            if unknown:
                raise ValueError(
                    f"Unknown columns in {self.name}: {unknown}"
                )

            for name, column in self.columns.items():
                value = row.get(name)
                if value is None:
                    if not column.nullable:
                        raise ValueError(
                            f"Column {name} cannot contain NULL"
                        )
                elif not isinstance(value, column.data_type):
                    raise ValueError(
                        f"Invalid type for {name}: "
                        f"expected {column.data_type.__name__}"
                    )

    @property
    def cardinality(self) -> int:
        return len(self.rows)


@dataclass(frozen=True)
class Predicate:
    column: str
    operator: Operator
    value: Any = None
    selectivity: Optional[float] = None

    def __post_init__(self) -> None:
        if not self.column:
            raise ValueError("Predicate column cannot be empty")

        if self.selectivity is not None:
            if not 0.0 <= self.selectivity <= 1.0:
                raise ValueError("Selectivity must be between 0 and 1")

        if self.operator in (Operator.IS_NULL, Operator.IS_NOT_NULL):
            if self.value is not None:
                raise ValueError("NULL predicates do not accept a value")

    def evaluate(self, row: dict[str, Any]) -> bool:
        actual = row.get(self.column)

        # SQL comparison predicates evaluate to UNKNOWN for NULL.
        # WHERE retains only TRUE, so UNKNOWN is rejected.
        if self.operator == Operator.IS_NULL:
            return actual is None

        if self.operator == Operator.IS_NOT_NULL:
            return actual is not None

        if actual is None:
            return False

        if self.operator == Operator.IN:
            return self.value is not None and actual in self.value

        try:
            if self.operator == Operator.EQ:
                return actual == self.value
            if self.operator == Operator.NE:
                return actual != self.value
            if self.operator == Operator.GT:
                return actual > self.value
            if self.operator == Operator.GE:
                return actual >= self.value
            if self.operator == Operator.LT:
                return actual < self.value
            if self.operator == Operator.LE:
                return actual <= self.value
        except TypeError as exc:
            raise ExecutionError(
                f"Incompatible comparison for {self.column}"
            ) from exc

        raise OptimizationError("Unsupported predicate")


# ============================================================
# 2. Statistics and cost estimation
# ============================================================

@dataclass
class TableStatistics:
    row_count: int
    distinct_counts: dict[str, int] = field(default_factory=dict)
    null_counts: dict[str, int] = field(default_factory=dict)

    @classmethod
    def from_table(cls, table: Table) -> TableStatistics:
        distinct = {}
        nulls = {}

        for column in table.columns:
            values = [row.get(column) for row in table.rows]
            distinct[column] = len({
                value for value in values if value is not None
            })
            nulls[column] = sum(value is None for value in values)

        return cls(table.cardinality, distinct, nulls)


@dataclass
class Cost:
    cpu: float = 0.0
    io: float = 0.0
    memory: float = 0.0

    @property
    def total(self) -> float:
        return self.cpu + self.io + self.memory

    def __add__(self, other: Cost) -> Cost:
        return Cost(
            self.cpu + other.cpu,
            self.io + other.io,
            self.memory + other.memory
        )


class CostEstimator:
    """Simplified cost model, not a PostgreSQL cost model."""

    @staticmethod
    def scan(rows: int) -> Cost:
        return Cost(cpu=float(rows), io=float(rows))

    @staticmethod
    def filter(rows: int, selectivity: float) -> Cost:
        return Cost(cpu=float(rows), io=0.0, memory=0.0)

    @staticmethod
    def nested_loop(left_rows: int, right_rows: int) -> Cost:
        return Cost(
            cpu=float(left_rows * right_rows),
            io=float(left_rows + right_rows)
        )

    @staticmethod
    def hash_join(left_rows: int, right_rows: int) -> Cost:
        return Cost(
            cpu=float(left_rows + right_rows),
            io=float(left_rows + right_rows),
            memory=float(right_rows)
        )

    @staticmethod
    def estimate_join_rows(
        left_rows: int,
        right_rows: int,
        left_distinct: int,
        right_distinct: int
    ) -> int:
        if left_rows == 0 or right_rows == 0:
            return 0

        denominator = max(1, left_distinct, right_distinct)
        return max(
            0,
            int((left_rows * right_rows) / denominator)
        )


# ============================================================
# 3. Relational operators
# ============================================================

@dataclass
class ExecutionResult:
    rows: list[dict[str, Any]]
    cost: Cost
    elapsed_seconds: float


class Relation:
    def execute(self) -> ExecutionResult:
        raise NotImplementedError

    def explain(self, depth: int = 0) -> str:
        raise NotImplementedError


@dataclass
class Scan(Relation):
    table: Table
    alias: str

    def execute(self) -> ExecutionResult:
        start = time.perf_counter()

        rows = [
            {f"{self.alias}.{key}": value for key, value in row.items()}
            for row in self.table.rows
        ]

        elapsed = time.perf_counter() - start

        return ExecutionResult(
            rows,
            CostEstimator.scan(len(rows)),
            elapsed
        )

    def explain(self, depth: int = 0) -> str:
        return (
            " " * depth
            + f"SCAN {self.table.name} AS {self.alias} "
            f"(rows={self.table.cardinality})"
        )


@dataclass
class Filter(Relation):
    child: Relation
    predicates: list[Predicate]

    def execute(self) -> ExecutionResult:
        result = self.child.execute()
        start = time.perf_counter()

        filtered = [
            row for row in result.rows
            if all(predicate.evaluate(row) for predicate in self.predicates)
        ]

        elapsed = time.perf_counter() - start

        return ExecutionResult(
            filtered,
            result.cost + CostEstimator.filter(
                len(result.rows), 1.0
            ),
            result.elapsed_seconds + elapsed
        )

    def explain(self, depth: int = 0) -> str:
        return (
            " " * depth
            + f"FILTER {self.predicates}\n"
            + self.child.explain(depth + 2)
        )


@dataclass
class Project(Relation):
    child: Relation
    columns: list[str]

    def execute(self) -> ExecutionResult:
        result = self.child.execute()

        for column in self.columns:
            if result.rows and column not in result.rows[0]:
                raise ExecutionError(f"Unknown projection: {column}")

        rows = [
            {column: row.get(column) for column in self.columns}
            for row in result.rows
        ]

        return ExecutionResult(
            rows,
            result.cost,
            result.elapsed_seconds
        )

    def explain(self, depth: int = 0) -> str:
        return (
            " " * depth
            + f"PROJECT {self.columns}\n"
            + self.child.explain(depth + 2)
        )


@dataclass
class Join(Relation):
    left: Relation
    right: Relation
    left_key: str
    right_key: str
    join_type: JoinType = JoinType.INNER
    algorithm: str = "hash"

    def execute(self) -> ExecutionResult:
        left_result = self.left.execute()
        right_result = self.right.execute()

        start = time.perf_counter()

        if self.algorithm == "hash":
            rows = self._hash_join(
                left_result.rows,
                right_result.rows
            )
            cost = CostEstimator.hash_join(
                len(left_result.rows),
                len(right_result.rows)
            )
        elif self.algorithm == "nested_loop":
            rows = self._nested_loop(
                left_result.rows,
                right_result.rows
            )
            cost = CostEstimator.nested_loop(
                len(left_result.rows),
                len(right_result.rows)
            )
        else:
            raise OptimizationError(
                f"Unsupported join algorithm: {self.algorithm}"
            )

        elapsed = time.perf_counter() - start

        return ExecutionResult(
            rows,
            left_result.cost + right_result.cost + cost,
            left_result.elapsed_seconds
            + right_result.elapsed_seconds
            + elapsed
        )

    def _combine(
        self,
        left: dict[str, Any],
        right: dict[str, Any]
    ) -> dict[str, Any]:
        overlap = set(left) & set(right)
        if overlap:
            raise ExecutionError(
                f"Duplicate qualified columns: {overlap}"
            )
        return {**left, **right}

    def _hash_join(
        self,
        left_rows: list[dict[str, Any]],
        right_rows: list[dict[str, Any]]
    ) -> list[dict[str, Any]]:
        # Build on the right and probe using left-side keys.
        index: dict[Any, list[dict[str, Any]]] = defaultdict(list)

        for row in right_rows:
            key = row.get(self.right_key)
            if key is not None:
                index[key].append(row)

        output = []

        for left_row in left_rows:
            key = left_row.get(self.left_key)
            matches = index.get(key, []) if key is not None else []

            if matches:
                for right_row in matches:
                    output.append(self._combine(left_row, right_row))
            elif self.join_type == JoinType.LEFT:
                null_right = {
                    key: None
                    for key in (
                        right_rows[0].keys() if right_rows else []
                    )
                }
                output.append(self._combine(left_row, null_right))

        return output

    def _nested_loop(
        self,
        left_rows: list[dict[str, Any]],
        right_rows: list[dict[str, Any]]
    ) -> list[dict[str, Any]]:
        output = []

        for left_row in left_rows:
            matches = [
                right_row
                for right_row in right_rows
                if left_row.get(self.left_key) is not None
                and left_row.get(self.left_key)
                == right_row.get(self.right_key)
            ]

            if matches:
                for right_row in matches:
                    output.append(self._combine(left_row, right_row))
            elif self.join_type == JoinType.LEFT:
                null_right = {
                    key: None
                    for key in (
                        right_rows[0].keys() if right_rows else []
                    )
                }
                output.append(self._combine(left_row, null_right))

        return output

    def explain(self, depth: int = 0) -> str:
        return (
            " " * depth
            + f"{self.algorithm.upper()} {self.join_type.value} JOIN "
            f"ON {self.left_key} = {self.right_key}\n"
            + self.left.explain(depth + 2)
            + "\n"
            + self.right.explain(depth + 2)
        )


# ============================================================
# 4. Predicate pushdown
# ============================================================

def predicate_pushdown(
    relation: Relation,
    alias: str,
    predicates: list[Predicate]
) -> Relation:
    """
    Push predicates below an inner join when their qualified
    columns belong exclusively to one input.

    Outer joins require additional NULL-preservation analysis.
    They are deliberately not rewritten here.
    """
    if not isinstance(relation, Join):
        return Filter(relation, predicates)

    if relation.join_type != JoinType.INNER:
        return Filter(relation, predicates)

    left_prefix = None
    right_prefix = None

    if isinstance(relation.left, Scan):
        left_prefix = relation.left.alias + "."
    if isinstance(relation.right, Scan):
        right_prefix = relation.right.alias + "."

    left_predicates = []
    right_predicates = []
    residual = []

    for predicate in predicates:
        if left_prefix and predicate.column.startswith(left_prefix):
            left_predicates.append(predicate)
        elif right_prefix and predicate.column.startswith(right_prefix):
            right_predicates.append(predicate)
        else:
            residual.append(predicate)

    left = relation.left
    right = relation.right

    if left_predicates:
        left = Filter(left, left_predicates)

    if right_predicates:
        right = Filter(right, right_predicates)

    optimized = Join(
        left,
        right,
        relation.left_key,
        relation.right_key,
        relation.join_type,
        relation.algorithm
    )

    if residual:
        return Filter(optimized, residual)

    return optimized


# ============================================================
# 5. Join ordering
# ============================================================

@dataclass
class JoinCandidate:
    name: str
    rows: int
    distinct_key: int
    cost: float
    plan: tuple[str, ...]


def optimize_join_order(
    tables: dict[str, Table],
    join_keys: dict[tuple[str, str], tuple[str, str]]
) -> tuple[str, ...]:
    """
    Dynamic programming for small inner-join graphs.

    Enumerates subsets and retains the cheapest valid connected
    order. Intended for a small number of relations.
    """
    names = list(tables)

    if not names:
        return ()

    if len(names) > 10:
        raise OptimizationError(
            "Dynamic programming is limited to 10 tables"
        )

    stats = {
        name: TableStatistics.from_table(table)
        for name, table in tables.items()
    }

    dp: dict[frozenset[str], JoinCandidate] = {}

    for name in names:
        dp[frozenset({name})] = JoinCandidate(
            name,
            tables[name].cardinality,
            max(
                stats[name].distinct_counts.values(),
                default=1
            ),
            float(tables[name].cardinality * 2),
            (name,)
        )

    for size in range(2, len(names) + 1):
        for subset_tuple in itertools.combinations(names, size):
            subset = frozenset(subset_tuple)
            best = None

            for left_size in range(1, size):
                for left_tuple in itertools.combinations(
                    subset_tuple, left_size
                ):
                    left_set = frozenset(left_tuple)
                    right_set = subset - left_set

                    left = dp.get(left_set)
                    right = dp.get(right_set)

                    if left is None or right is None:
                        continue

                    connected = any(
                        (a, b) in join_keys or (b, a) in join_keys
                        for a in left_set
                        for b in right_set
                    )

                    if not connected:
                        continue

                    output_rows = max(
                        1,
                        int(
                            left.rows * right.rows
                            / max(
                                1,
                                left.distinct_key,
                                right.distinct_key
                            )
                        )
                    )

                    candidate_cost = (
                        left.cost
                        + right.cost
                        + left.rows
                        + right.rows
                    )

                    candidate = JoinCandidate(
                        ",".join(sorted(subset)),
                        output_rows,
                        max(1, min(
                            left.distinct_key,
                            right.distinct_key
                        )),
                        candidate_cost,
                        left.plan + right.plan
                    )

                    if best is None or candidate.cost < best.cost:
                        best = candidate

            if best is not None:
                dp[subset] = best

    result = dp.get(frozenset(names))

    if result is None:
        raise OptimizationError(
            "Join graph is disconnected or has missing join conditions"
        )

    return result.plan


# ============================================================
# 6. Subquery transformations
# ============================================================

def exists_semijoin(
    outer_rows: list[dict[str, Any]],
    inner_rows: list[dict[str, Any]],
    outer_key: str,
    inner_key: str
) -> list[dict[str, Any]]:
    """
    EXISTS semantics: preserve each qualifying outer row once,
    regardless of the number of matching inner rows.
    """
    inner_keys = {
        row.get(inner_key)
        for row in inner_rows
        if row.get(inner_key) is not None
    }

    return [
        row for row in outer_rows
        if row.get(outer_key) is not None
        and row.get(outer_key) in inner_keys
    ]


def not_exists_antijoin(
    outer_rows: list[dict[str, Any]],
    inner_rows: list[dict[str, Any]],
    outer_key: str,
    inner_key: str
) -> list[dict[str, Any]]:
    """NOT EXISTS semantics using an anti-join."""
    inner_keys = {
        row.get(inner_key)
        for row in inner_rows
        if row.get(inner_key) is not None
    }

    return [
        row for row in outer_rows
        if row.get(outer_key) is None
        or row.get(outer_key) not in inner_keys
    ]


def correlated_aggregate(
    outer_rows: list[dict[str, Any]],
    inner_rows: list[dict[str, Any]],
    outer_key: str,
    inner_key: str,
    amount_column: str
) -> list[dict[str, Any]]:
    """
    Rewrites repeated correlated aggregation into one grouped
    aggregation followed by a lookup.
    """
    totals: dict[Any, float] = defaultdict(float)

    for row in inner_rows:
        key = row.get(inner_key)
        amount = row.get(amount_column)

        if key is not None and amount is not None:
            totals[key] += float(amount)

    return [
        {
            **row,
            "aggregate_total": totals.get(row.get(outer_key), 0.0)
        }
        for row in outer_rows
    ]


# ============================================================
# 7. Example database
# ============================================================

def build_database() -> dict[str, Table]:
    customers = Table(
        "customers",
        {
            "customer_id": Column("customer_id", int, False),
            "name": Column("name", str, False),
            "city": Column("city", str, True),
            "active": Column("active", bool, False)
        },
        [
            {"customer_id": 1, "name": "Aarav", "city": "Lucknow", "active": True},
            {"customer_id": 2, "name": "Meera", "city": "Delhi", "active": True},
            {"customer_id": 3, "name": "Kabir", "city": "Lucknow", "active": False},
            {"customer_id": 4, "name": "Anaya", "city": "Mumbai", "active": True},
            {"customer_id": 5, "name": "Ishaan", "city": None, "active": True}
        ]
    )

    orders = Table(
        "orders",
        {
            "order_id": Column("order_id", int, False),
            "customer_id": Column("customer_id", int, False),
            "amount": Column("amount", float, False),
            "status": Column("status", str, False)
        },
        [
            {"order_id": 101, "customer_id": 1, "amount": 1200.0, "status": "PAID"},
            {"order_id": 102, "customer_id": 1, "amount": 800.0, "status": "PENDING"},
            {"order_id": 103, "customer_id": 2, "amount": 2500.0, "status": "PAID"},
            {"order_id": 104, "customer_id": 3, "amount": 400.0, "status": "CANCELLED"},
            {"order_id": 105, "customer_id": 4, "amount": 3500.0, "status": "PAID"},
            {"order_id": 106, "customer_id": 4, "amount": 900.0, "status": "PAID"}
        ]
    )

    products = Table(
        "products",
        {
            "product_id": Column("product_id", int, False),
            "name": Column("name", str, False),
            "price": Column("price", float, False)
        },
        [
            {"product_id": 10, "name": "Laptop", "price": 65000.0},
            {"product_id": 11, "name": "Keyboard", "price": 1500.0},
            {"product_id": 12, "name": "Monitor", "price": 12000.0}
        ]
    )

    return {
        "customers": customers,
        "orders": orders,
        "products": products
    }


# ============================================================
# 8. Query execution demonstration
# ============================================================

def demonstrate_optimization(database: dict[str, Table]) -> None:
    customer_scan = Scan(database["customers"], "c")
    order_scan = Scan(database["orders"], "o")

    original_join = Join(
        customer_scan,
        order_scan,
        "c.customer_id",
        "o.customer_id",
        JoinType.INNER,
        "nested_loop"
    )

    predicates = [
        Predicate(
            "c.city",
            Operator.EQ,
            "Lucknow",
            0.4
        ),
        Predicate(
            "o.status",
            Operator.EQ,
            "PAID",
            0.6
        )
    ]

    optimized_join = predicate_pushdown(
        original_join,
        "c",
        predicates
    )

    print("\n=== ORIGINAL QUERY PLAN ===")
    print(original_join.explain())

    print("\n=== OPTIMIZED QUERY PLAN ===")
    print(optimized_join.explain())

    original_result = Filter(
        original_join,
        predicates
    ).execute()

    optimized_result = optimized_join.execute()

    assert sorted(
        json.dumps(row, sort_keys=True) for row in original_result.rows
    ) == sorted(
        json.dumps(row, sort_keys=True) for row in optimized_result.rows
    )

    print("\n=== EXECUTION RESULTS ===")
    print("Rows returned:", len(optimized_result.rows))
    print("Estimated plan cost:", optimized_result.cost.total)
    print("Elapsed seconds:", optimized_result.elapsed_seconds)

    for row in optimized_result.rows:
        print(row)


# ============================================================
# 9. Join-order demonstration
# ============================================================

def demonstrate_join_order(
    database: dict[str, Table]
) -> None:
    graph = {
        ("customers", "orders"): ("customer_id", "customer_id"),
        ("orders", "products"): ("product_id", "product_id")
    }

    # The product relationship is illustrative; the example data
    # does not contain product_id in orders, so this graph is
    # deliberately not executed.
    valid_graph = {
        ("customers", "orders"): ("customer_id", "customer_id")
    }

    order = optimize_join_order(
        {
            "customers": database["customers"],
            "orders": database["orders"]
        },
        valid_graph
    )

    print("\n=== COST-BASED JOIN ORDER ===")
    print(" -> ".join(order))


# ============================================================
# 10. Subquery rewrite demonstration
# ============================================================

def demonstrate_subquery_rewrites(
    database: dict[str, Table]
) -> None:
    customers = database["customers"].rows
    orders = database["orders"].rows

    print("\n=== EXISTS / SEMI-JOIN ===")

    qualifying = exists_semijoin(
        customers,
        orders,
        "customer_id",
        "customer_id"
    )

    for customer in qualifying:
        print(customer["name"])

    print("\n=== NOT EXISTS / ANTI-JOIN ===")

    non_ordering = not_exists_antijoin(
        customers,
        orders,
        "customer_id",
        "customer_id"
    )

    for customer in non_ordering:
        print(customer["name"])

    print("\n=== CORRELATED AGGREGATE REWRITE ===")

    totals = correlated_aggregate(
        customers,
        orders,
        "customer_id",
        "customer_id",
        "amount"
    )

    for row in totals:
        print(row["name"], row["aggregate_total"])


# ============================================================
# 11. Edge cases and validation
# ============================================================

def run_tests() -> None:
    database = build_database()

    assert Predicate(
        "value", Operator.EQ, 10
    ).evaluate({"value": 10})

    assert not Predicate(
        "value", Operator.EQ, 10
    ).evaluate({"value": None})

    assert Predicate(
        "value", Operator.IS_NULL
    ).evaluate({"value": None})

    assert not Predicate(
        "value", Operator.IS_NOT_NULL
    ).evaluate({"value": None})

    assert exists_semijoin(
        [{"id": 1}, {"id": 2}],
        [{"ref": 1}, {"ref": 1}],
        "id",
        "ref"
    ) == [{"id": 1}]

    assert len(not_exists_antijoin(
        [{"id": 1}, {"id": 2}],
        [{"ref": 1}],
        "id",
        "ref"
    )) == 1

    assert CostEstimator.estimate_join_rows(
        100, 200, 10, 20
    ) == 1000

    try:
        Predicate("x", Operator.EQ, 1, 1.5)
        raise AssertionError("Invalid selectivity was accepted")
    except ValueError:
        pass

    try:
        Table(
            "invalid",
            {"id": Column("id", int, False)},
            [{"id": None}]
        )
        raise AssertionError("Invalid NULL was accepted")
    except ValueError:
        pass

    # Empty relations must execute without failure.
    empty = Table(
        "empty",
        {"id": Column("id", int, False)},
        []
    )

    assert Scan(empty, "e").execute().rows == []

    print("\nAll validation tests passed.")


# ============================================================
# 12. Entry point
# ============================================================

def main() -> None:
    random.seed(42)

    database = build_database()

    print("QUERY OPTIMIZATION ENGINE")
    print("=========================")

    demonstrate_optimization(database)
    demonstrate_join_order(database)
    demonstrate_subquery_rewrites(database)
    run_tests()


if __name__ == "__main__":
    main()
