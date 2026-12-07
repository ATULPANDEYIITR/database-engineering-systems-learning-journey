#!/usr/bin/env python3
"""
Table Partition Strategy: Partition Pruning and Maintenance

A self-contained simulation of a time-based partitioned data platform.

Features:
- RANGE partitioning by date
- Monthly partition creation
- Partition routing
- Partition pruning
- Partition-level indexing
- Retention management
- Partition maintenance
- Query-cost estimation
- Validation and failure handling
- JSON reporting
"""

from __future__ import annotations

import json
import logging
from dataclasses import dataclass, field, asdict
from datetime import date, datetime, timedelta
from enum import Enum
from pathlib import Path
from typing import Optional


logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s"
)
logger = logging.getLogger("partition_engine")


class PartitionError(Exception):
    """Base exception for partition operations."""


class PartitionNotFoundError(PartitionError):
    pass


class InvalidPartitionError(PartitionError):
    pass


class RetentionError(PartitionError):
    pass


class PartitionStatus(Enum):
    ACTIVE = "ACTIVE"
    EMPTY = "EMPTY"
    DETACHED = "DETACHED"


@dataclass
class Event:
    event_id: int
    event_date: date
    customer_id: int
    amount: float
    category: str

    def validate(self) -> None:
        if self.event_id <= 0:
            raise ValueError("Event ID must be positive.")
        if self.customer_id <= 0:
            raise ValueError("Customer ID must be positive.")
        if self.amount < 0:
            raise ValueError("Amount cannot be negative.")
        if not self.category.strip():
            raise ValueError("Category cannot be empty.")
        if not isinstance(self.event_date, date):
            raise ValueError("Event date must be a date.")


@dataclass
class Partition:
    name: str
    start_date: date
    end_date: date
    rows: list[Event] = field(default_factory=list)
    indexes: set[str] = field(default_factory=set)
    status: PartitionStatus = PartitionStatus.EMPTY

    @property
    def row_count(self) -> int:
        return len(self.rows)

    @property
    def size_bytes(self) -> int:
        # Approximation for educational cost estimation.
        return self.row_count * 128

    def contains(self, event_date: date) -> bool:
        return self.start_date <= event_date < self.end_date

    def insert(self, event: Event) -> None:
        if not self.contains(event.event_date):
            raise InvalidPartitionError(
                f"{event.event_date} is outside {self.name}"
            )

        if any(row.event_id == event.event_id for row in self.rows):
            raise ValueError(f"Duplicate event ID: {event.event_id}")

        self.rows.append(event)
        self.status = PartitionStatus.ACTIVE


def month_start(value: date) -> date:
    return value.replace(day=1)


def next_month(value: date) -> date:
    if value.month == 12:
        return date(value.year + 1, 1, 1)
    return date(value.year, value.month + 1, 1)


def month_name(value: date) -> str:
    return f"events_{value.year}_{value.month:02d}"


class PartitionManager:
    def __init__(self, retention_months: int = 12):
        if retention_months < 1:
            raise ValueError("Retention must be at least one month.")

        self.partitions: dict[str, Partition] = {}
        self.event_ids: set[int] = set()
        self.retention_months = retention_months
        self.maintenance_history: list[dict] = []

    def create_partition(self, start: date) -> Partition:
        start = month_start(start)
        end = next_month(start)
        name = month_name(start)

        if name in self.partitions:
            return self.partitions[name]

        partition = Partition(
            name=name,
            start_date=start,
            end_date=end
        )

        self.partitions[name] = partition
        logger.info("Created partition %s", name)
        return partition

    def create_partitions(
        self,
        start: date,
        end: date
    ) -> list[str]:
        if start >= end:
            raise ValueError("Partition range must be non-empty.")

        current = month_start(start)
        created = []

        while current < end:
            partition = self.create_partition(current)
            created.append(partition.name)
            current = next_month(current)

        return created

    def find_partition(self, event_date: date) -> Partition:
        name = month_name(event_date)
        partition = self.partitions.get(name)

        if partition is None:
            raise PartitionNotFoundError(
                f"No partition exists for {event_date}. "
                f"Create {name} before inserting."
            )

        if not partition.contains(event_date):
            raise InvalidPartitionError("Partition boundary mismatch.")

        return partition

    def insert(self, event: Event) -> None:
        event.validate()

        if event.event_id in self.event_ids:
            raise ValueError(
                f"Event ID {event.event_id} already exists."
            )

        partition = self.find_partition(event.event_date)
        partition.insert(event)
        self.event_ids.add(event.event_id)

    def insert_batch(self, events: list[Event]) -> int:
        """
        Validate the complete batch before changing partition state.
        This prevents partial inserts caused by invalid input.
        """
        seen = set(self.event_ids)

        for event in events:
            event.validate()

            if event.event_id in seen:
                raise ValueError(
                    f"Duplicate event ID: {event.event_id}"
                )

            self.find_partition(event.event_date)
            seen.add(event.event_id)

        for event in events:
            self.insert(event)

        return len(events)

    def create_index(self, index_name: str) -> None:
        if not index_name.strip():
            raise ValueError("Index name cannot be empty.")

        for partition in self.partitions.values():
            partition.indexes.add(index_name)

        logger.info("Index %s created on all partitions", index_name)

    def prune(
        self,
        start: date,
        end: date
    ) -> tuple[list[str], list[str]]:
        """
        Identify partitions whose ranges overlap the query interval.

        A partition is excluded if its range cannot contain a matching
        row. The query interval is half-open: [start, end).
        """
        if start >= end:
            raise ValueError("Query start must precede query end.")

        selected = []
        skipped = []

        for partition in self.partitions.values():
            overlaps = (
                partition.start_date < end
                and partition.end_date > start
            )

            if overlaps:
                selected.append(partition.name)
            else:
                skipped.append(partition.name)

        return sorted(selected), sorted(skipped)

    def query(
        self,
        start: date,
        end: date,
        category: Optional[str] = None
    ) -> dict:
        selected, skipped = self.prune(start, end)
        results = []
        scanned_rows = 0

        for name in selected:
            partition = self.partitions[name]

            for event in partition.rows:
                scanned_rows += 1

                if not start <= event.event_date < end:
                    continue

                if category and event.category != category:
                    continue

                results.append(event)

        results.sort(key=lambda item: (item.event_date, item.event_id))

        total_rows = sum(
            partition.row_count
            for partition in self.partitions.values()
        )

        return {
            "results": results,
            "partitions_scanned": selected,
            "partitions_pruned": skipped,
            "scanned_rows": scanned_rows,
            "total_rows": total_rows,
            "pruning_ratio": (
                len(skipped) / len(self.partitions)
                if self.partitions else 0
            )
        }

    def maintain_retention(
        self,
        current_date: date
    ) -> list[str]:
        """
        Remove partitions whose complete date range falls before
        the configured retention cutoff.
        """
        cutoff = month_start(current_date)

        for _ in range(self.retention_months - 1):
            previous_month = cutoff.replace(day=1)
            if previous_month.month == 1:
                cutoff = date(previous_month.year - 1, 12, 1)
            else:
                cutoff = date(
                    previous_month.year,
                    previous_month.month - 1,
                    1
                )

        removed = []

        for name, partition in list(self.partitions.items()):
            if partition.end_date <= cutoff:
                removed.append(name)

                for event in partition.rows:
                    self.event_ids.discard(event.event_id)

                del self.partitions[name]

        self.maintenance_history.append({
            "operation": "RETENTION",
            "cutoff": cutoff.isoformat(),
            "removed": removed
        })

        logger.info("Retention removed %d partitions", len(removed))
        return removed

    def analyze(self) -> dict:
        report = []

        for partition in sorted(
            self.partitions.values(),
            key=lambda item: item.start_date
        ):
            report.append({
                "name": partition.name,
                "start": partition.start_date.isoformat(),
                "end": partition.end_date.isoformat(),
                "rows": partition.row_count,
                "size_bytes": partition.size_bytes,
                "indexes": sorted(partition.indexes),
                "status": partition.status.value
            })

        return {
            "partition_count": len(report),
            "total_rows": sum(p["rows"] for p in report),
            "estimated_size_bytes": sum(
                p["size_bytes"] for p in report
            ),
            "partitions": report,
            "maintenance_history": self.maintenance_history
        }

    def export_report(self, filename: str) -> None:
        path = Path(filename)

        if path.suffix.lower() != ".json":
            raise ValueError("Report filename must end in .json")

        path.write_text(
            json.dumps(self.analyze(), indent=2),
            encoding="utf-8"
        )


def create_sample_events() -> list[Event]:
    return [
        Event(1001, date(2026, 1, 5), 101, 1200.00, "SALES"),
        Event(1002, date(2026, 1, 15), 102, 800.00, "SUPPORT"),
        Event(1003, date(2026, 2, 3), 103, 2100.00, "SALES"),
        Event(1004, date(2026, 2, 19), 104, 500.00, "FINANCE"),
        Event(1005, date(2026, 3, 8), 105, 1500.00, "SALES"),
        Event(1006, date(2026, 3, 21), 106, 900.00, "SUPPORT"),
        Event(1007, date(2026, 4, 11), 107, 3000.00, "FINANCE"),
        Event(1008, date(2026, 4, 25), 108, 700.00, "SALES"),
        Event(1009, date(2026, 5, 2), 109, 1100.00, "SALES"),
        Event(1010, date(2026, 5, 17), 110, 400.00, "SUPPORT"),
        Event(1011, date(2026, 6, 6), 111, 1800.00, "FINANCE"),
        Event(1012, date(2026, 6, 22), 112, 950.00, "SALES"),
    ]


def run_tests(manager: PartitionManager) -> None:
    assert len(manager.partitions) == 6
    assert len(manager.event_ids) == 12

    selected, skipped = manager.prune(
        date(2026, 2, 1),
        date(2026, 4, 1)
    )

    assert selected == ["events_2026_02", "events_2026_03"]
    assert len(skipped) == 4

    result = manager.query(
        date(2026, 1, 1),
        date(2026, 3, 1),
        category="SALES"
    )

    assert len(result["results"]) == 2
    assert result["partitions_scanned"] == [
        "events_2026_01",
        "events_2026_02"
    ]

    try:
        manager.insert(
            Event(2000, date(2026, 7, 1), 200, 100, "SALES")
        )
        raise AssertionError("Missing partition should fail.")
    except PartitionNotFoundError:
        pass

    try:
        manager.insert(
            Event(1001, date(2026, 1, 5), 101, 100, "SALES")
        )
        raise AssertionError("Duplicate ID should fail.")
    except ValueError:
        pass

    logger.info("All assertions passed.")


def main() -> None:
    manager = PartitionManager(retention_months=4)

    manager.create_partitions(
        date(2026, 1, 1),
        date(2026, 7, 1)
    )

    manager.create_index("idx_customer_id")
    manager.create_index("idx_category")

    inserted = manager.insert_batch(create_sample_events())
    print(f"\nInserted events: {inserted}")

    result = manager.query(
        date(2026, 2, 1),
        date(2026, 5, 1)
    )

    print("\nPARTITION PRUNING")
    print("Partitions scanned:", result["partitions_scanned"])
    print("Partitions skipped:", result["partitions_pruned"])
    print("Rows scanned:", result["scanned_rows"])
    print("Pruning ratio:", f"{result['pruning_ratio']:.2%}")

    print("\nQUERY RESULTS")
    for event in result["results"]:
        print(asdict(event))

    print("\nPARTITION INVENTORY")
    print(json.dumps(manager.analyze(), indent=2))

    run_tests(manager)

    removed = manager.maintain_retention(date(2026, 7, 15))

    print("\nRETENTION MAINTENANCE")
    print("Removed partitions:", removed)
    print("Remaining partitions:", len(manager.partitions))

    manager.export_report("partition_report.json")
    print("Report written to partition_report.json")


if __name__ == "__main__":
    main()
