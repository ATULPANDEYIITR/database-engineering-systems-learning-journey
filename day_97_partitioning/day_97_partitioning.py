#!/usr/bin/env python3
"""
Partitioning: Range, List, and Hash Partitioning

A self-contained partition-management simulator covering:
- Partition metadata and routing
- Range, list, and hash partitioning
- Insert, query, update, and delete operations
- Partition pruning
- Default partitions
- Boundary validation
- Partition statistics
- JSON persistence
- Unit-style assertions
"""

from __future__ import annotations

import hashlib
import json
import logging
from collections import defaultdict
from dataclasses import asdict, dataclass
from datetime import date, datetime
from enum import Enum
from pathlib import Path
from typing import Any, Iterable


logging.basicConfig(
    level=logging.INFO,
    format="%(levelname)s: %(message)s"
)
logger = logging.getLogger("partitioning")


class PartitionType(Enum):
    RANGE = "range"
    LIST = "list"
    HASH = "hash"


class PartitionError(Exception):
    pass


class PartitionNotFoundError(PartitionError):
    pass


class DuplicateRecordError(PartitionError):
    pass


@dataclass(frozen=True)
class Partition:
    name: str
    partition_type: PartitionType
    lower_bound: Any = None
    upper_bound: Any = None
    values: tuple = ()
    modulus: int = 0
    remainder: int = 0
    is_default: bool = False

    def matches(self, value: Any) -> bool:
        if self.is_default:
            return False

        if self.partition_type == PartitionType.RANGE:
            return self.lower_bound <= value < self.upper_bound

        if self.partition_type == PartitionType.LIST:
            return value in self.values

        if self.partition_type == PartitionType.HASH:
            return stable_hash(value) % self.modulus == self.remainder

        return False


def stable_hash(value: Any) -> int:
    """Produce deterministic hash values across process executions."""
    encoded = str(value).encode("utf-8")
    digest = hashlib.sha256(encoded).digest()
    return int.from_bytes(digest[:8], byteorder="big")


@dataclass
class Record:
    record_id: int
    partition_key: Any
    payload: dict[str, Any]
    created_at: str

    def to_dict(self) -> dict:
        return asdict(self)


class PartitionManager:

    def __init__(self, partition_type: PartitionType):
        self.partition_type = partition_type
        self.partitions: list[Partition] = []
        self.default_partition: Partition | None = None
        self.storage: dict[str, dict[int, Record]] = defaultdict(dict)
        self.record_index: dict[int, str] = {}

    def add_partition(self, partition: Partition) -> None:
        if partition.partition_type != self.partition_type:
            raise PartitionError("Partition type mismatch")

        if any(p.name == partition.name for p in self.partitions):
            raise PartitionError("Partition name already exists")

        if partition.is_default:
            if self.default_partition is not None:
                raise PartitionError("Only one default partition is allowed")
            self.default_partition = partition
            self.partitions.append(partition)
            return

        if self.partition_type == PartitionType.RANGE:
            if partition.lower_bound is None or partition.upper_bound is None:
                raise PartitionError("Range bounds are required")
            if partition.lower_bound >= partition.upper_bound:
                raise PartitionError("Invalid range boundaries")

            for existing in self.partitions:
                if existing.is_default:
                    continue
                if (
                    partition.lower_bound < existing.upper_bound
                    and existing.lower_bound < partition.upper_bound
                ):
                    raise PartitionError("Overlapping range partitions")

        elif self.partition_type == PartitionType.LIST:
            if not partition.values:
                raise PartitionError("List partition requires values")

            existing_values = {
                value
                for existing in self.partitions
                if not existing.is_default
                for value in existing.values
            }

            if existing_values.intersection(partition.values):
                raise PartitionError("Duplicate list partition values")

        elif self.partition_type == PartitionType.HASH:
            if partition.modulus <= 0:
                raise PartitionError("Hash modulus must be positive")

            if not 0 <= partition.remainder < partition.modulus:
                raise PartitionError("Invalid hash remainder")

            if any(
                p.modulus != partition.modulus
                for p in self.partitions if not p.is_default
            ):
                raise PartitionError("All hash partitions must share a modulus")

            if any(
                p.remainder == partition.remainder
                for p in self.partitions if not p.is_default
            ):
                raise PartitionError("Duplicate hash remainder")

        self.partitions.append(partition)

    def route(self, value: Any) -> Partition:
        if value is None:
            raise PartitionError("Partition key cannot be NULL")

        for partition in self.partitions:
            if partition.matches(value):
                return partition

        if self.default_partition is not None:
            return self.default_partition

        raise PartitionNotFoundError(
            f"No partition matches key: {value}"
        )

    def insert(self, record: Record) -> str:
        if record.record_id <= 0:
            raise PartitionError("Record ID must be positive")

        if record.record_id in self.record_index:
            raise DuplicateRecordError("Duplicate record ID")

        partition = self.route(record.partition_key)

        self.storage[partition.name][record.record_id] = record
        self.record_index[record.record_id] = partition.name

        return partition.name

    def get(self, record_id: int) -> Record | None:
        partition_name = self.record_index.get(record_id)

        if partition_name is None:
            return None

        return self.storage[partition_name].get(record_id)

    def query(
        self,
        predicate=None,
        partition_names: set[str] | None = None
    ) -> list[Record]:

        selected = partition_names or {
            p.name for p in self.partitions
        }

        result = []

        for name in selected:
            if name not in self.storage and not any(
                p.name == name for p in self.partitions
            ):
                raise PartitionNotFoundError(name)

            for record in self.storage[name].values():
                if predicate is None or predicate(record):
                    result.append(record)

        return sorted(result, key=lambda r: r.record_id)

    def update(self, record_id: int, new_key: Any) -> str:
        old_partition = self.record_index.get(record_id)

        if old_partition is None:
            raise PartitionNotFoundError("Record does not exist")

        new_partition = self.route(new_key)

        record = self.storage[old_partition].pop(record_id)
        record.partition_key = new_key

        self.storage[new_partition.name][record_id] = record
        self.record_index[record_id] = new_partition.name

        return new_partition.name

    def delete(self, record_id: int) -> bool:
        partition_name = self.record_index.pop(record_id, None)

        if partition_name is None:
            return False

        del self.storage[partition_name][record_id]
        return True

    def prune_range(self, lower: Any, upper: Any) -> set[str]:
        if self.partition_type != PartitionType.RANGE:
            raise PartitionError("Range pruning requires range partitioning")

        if lower >= upper:
            raise PartitionError("Invalid query interval")

        return {
            p.name
            for p in self.partitions
            if p.is_default or (
                p.lower_bound < upper and lower < p.upper_bound
            )
        }

    def statistics(self) -> dict:
        return {
            partition.name: {
                "records": len(self.storage[partition.name]),
                "type": self.partition_type.value,
                "default": partition.is_default
            }
            for partition in self.partitions
        }

    def export_json(self, filename: str) -> None:
        data = {
            "partition_type": self.partition_type.value,
            "records": [
                record.to_dict()
                for record in self.query()
            ]
        }

        path = Path(filename)
        temporary = path.with_suffix(path.suffix + ".tmp")

        temporary.write_text(
            json.dumps(data, indent=2),
            encoding="utf-8"
        )
        temporary.replace(path)

    def import_records(self, filename: str) -> int:
        data = json.loads(
            Path(filename).read_text(encoding="utf-8")
        )

        if data["partition_type"] != self.partition_type.value:
            raise PartitionError("Incompatible partition configuration")

        imported = 0

        for item in data["records"]:
            record = Record(**item)
            self.insert(record)
            imported += 1

        return imported


def build_range_manager() -> PartitionManager:
    manager = PartitionManager(PartitionType.RANGE)

    manager.add_partition(Partition(
        "orders_2026_q1",
        PartitionType.RANGE,
        lower_bound=1,
        upper_bound=1001
    ))

    manager.add_partition(Partition(
        "orders_2026_q2",
        PartitionType.RANGE,
        lower_bound=1001,
        upper_bound=2001
    ))

    manager.add_partition(Partition(
        "orders_2026_q3",
        PartitionType.RANGE,
        lower_bound=2001,
        upper_bound=3001
    ))

    manager.add_partition(Partition(
        "orders_default",
        PartitionType.RANGE,
        is_default=True
    ))

    return manager


def build_list_manager() -> PartitionManager:
    manager = PartitionManager(PartitionType.LIST)

    manager.add_partition(Partition(
        "region_north",
        PartitionType.LIST,
        values=("DELHI", "LUCKNOW", "CHANDIGARH")
    ))

    manager.add_partition(Partition(
        "region_south",
        PartitionType.LIST,
        values=("CHENNAI", "BENGALURU", "HYDERABAD")
    ))

    manager.add_partition(Partition(
        "region_west",
        PartitionType.LIST,
        values=("MUMBAI", "PUNE", "AHMEDABAD")
    ))

    manager.add_partition(Partition(
        "region_default",
        PartitionType.LIST,
        is_default=True
    ))

    return manager


def build_hash_manager() -> PartitionManager:
    manager = PartitionManager(PartitionType.HASH)

    for remainder in range(4):
        manager.add_partition(Partition(
            f"tenant_hash_{remainder}",
            PartitionType.HASH,
            modulus=4,
            remainder=remainder
        ))

    return manager


def make_record(
    record_id: int,
    key: Any,
    **payload: Any
) -> Record:
    return Record(
        record_id=record_id,
        partition_key=key,
        payload=payload,
        created_at=datetime.now().isoformat(timespec="seconds")
    )


def demonstrate() -> None:
    print("\n=== RANGE PARTITIONING ===")

    ranges = build_range_manager()

    for record_id in (100, 1100, 2100, 3500):
        partition = ranges.insert(
            make_record(record_id, record_id, amount=record_id * 10)
        )
        print(f"Record {record_id} -> {partition}")

    selected = ranges.prune_range(900, 2200)
    print("Partitions selected by pruning:", sorted(selected))

    results = ranges.query(
        lambda record: 900 <= record.partition_key < 2200,
        selected
    )
    print("Range query results:", [r.record_id for r in results])

    print("\n=== LIST PARTITIONING ===")

    regions = build_list_manager()

    for record_id, region in enumerate(
        ("DELHI", "LUCKNOW", "MUMBAI", "GOA"),
        start=1
    ):
        print(
            region,
            "->",
            regions.insert(make_record(record_id, region, amount=500))
        )

    print("\n=== HASH PARTITIONING ===")

    tenants = build_hash_manager()

    for tenant_id in range(101, 109):
        partition = tenants.insert(
            make_record(tenant_id, tenant_id, active=True)
        )
        print(f"Tenant {tenant_id} -> {partition}")

    print("\n=== UPDATE AND DELETE ===")

    new_partition = tenants.update(101, 205)
    print("Updated tenant 101:", new_partition)

    print("Deleted tenant 102:", tenants.delete(102))
    print("Deleted missing tenant:", tenants.delete(999))

    print("\n=== PARTITION STATISTICS ===")

    for name, stats in tenants.statistics().items():
        print(name, stats)

    print("\n=== JSON PERSISTENCE ===")

    filename = "partition_records.json"
    tenants.export_json(filename)

    restored = build_hash_manager()
    count = restored.import_records(filename)

    print("Restored records:", count)
    Path(filename).unlink(missing_ok=True)


def run_tests() -> None:
    manager = build_range_manager()

    assert manager.insert(make_record(1, 1)) == "orders_2026_q1"
    assert manager.insert(make_record(2, 1001)) == "orders_2026_q2"
    assert manager.insert(make_record(3, 3001)) == "orders_default"

    assert len(manager.query()) == 3
    assert manager.get(2) is not None
    assert manager.delete(2)
    assert manager.get(2) is None

    try:
        manager.insert(make_record(1, 10))
        raise AssertionError("Duplicate ID was accepted")
    except DuplicateRecordError:
        pass

    try:
        manager.route(None)
        raise AssertionError("NULL partition key was accepted")
    except PartitionError:
        pass

    try:
        manager.add_partition(Partition(
            "overlapping",
            PartitionType.RANGE,
            lower_bound=500,
            upper_bound=1500
        ))
        raise AssertionError("Overlapping partition was accepted")
    except PartitionError:
        pass

    hash_manager = build_hash_manager()
    assert hash_manager.route(100).name == hash_manager.route(100).name

    list_manager = build_list_manager()
    assert list_manager.route("LUCKNOW").name == "region_north"
    assert list_manager.route("GOA").name == "region_default"

    print("All partitioning tests passed.")


if __name__ == "__main__":
    run_tests()
    demonstrate()
