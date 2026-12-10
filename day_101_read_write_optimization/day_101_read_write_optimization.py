#!/usr/bin/env python3
"""
Read/Write Optimization: Workload Separation and Read Replicas.

Models:
- Primary database write processing.
- Read-only replica routing.
- Replication lag and replica health.
- Strong, bounded-staleness, and eventual consistency.
- Read-your-writes consistency.
- Automatic fallback to the primary.
- Idempotent writes and optimistic concurrency.
- Workload metrics and routing diagnostics.

Python 3.10+; standard library only.
"""

from __future__ import annotations

import json
import logging
import random
import threading
import time

from collections import defaultdict
from dataclasses import asdict, dataclass, field
from enum import Enum
from pathlib import Path
from typing import Any


logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
)
logger = logging.getLogger("database-router")


class DatabaseError(Exception):
    """Base database simulation exception."""


class ValidationError(DatabaseError):
    """Invalid request or configuration."""


class ReplicaUnavailable(DatabaseError):
    """No eligible replica is available."""


class VersionConflict(DatabaseError):
    """Optimistic concurrency check failed."""


class Consistency(Enum):
    STRONG = "strong"
    BOUNDED = "bounded"
    EVENTUAL = "eventual"
    READ_YOUR_WRITES = "read_your_writes"


class NodeRole(Enum):
    PRIMARY = "primary"
    REPLICA = "replica"


class NodeStatus(Enum):
    HEALTHY = "healthy"
    DEGRADED = "degraded"
    OFFLINE = "offline"


@dataclass(frozen=True)
class DatabaseRecord:
    record_id: int
    customer: str
    amount: float
    version: int


@dataclass
class Metrics:
    reads: int = 0
    writes: int = 0
    primary_reads: int = 0
    replica_reads: int = 0
    fallbacks: int = 0
    rejected_reads: int = 0
    conflicts: int = 0
    total_latency_ms: float = 0.0
    stale_reads: int = 0

    def report(self) -> dict[str, Any]:
        total_reads = self.primary_reads + self.replica_reads
        return {
            **asdict(self),
            "replica_read_percentage": round(
                self.replica_reads / total_reads * 100, 2
            ) if total_reads else 0.0,
            "average_latency_ms": round(
                self.total_latency_ms / (self.reads + self.writes), 3
            ) if self.reads + self.writes else 0.0,
        }


@dataclass
class DatabaseNode:
    name: str
    role: NodeRole
    status: NodeStatus = NodeStatus.HEALTHY
    applied_version: int = 0
    data: dict[int, DatabaseRecord] = field(default_factory=dict)
    replication_delay_ms: float = 0.0
    weight: int = 1
    last_heartbeat: float = field(default_factory=time.monotonic)

    def is_available(self) -> bool:
        return (
            self.status == NodeStatus.HEALTHY
            and time.monotonic() - self.last_heartbeat < 60
        )


class DatabaseCluster:
    """Thread-safe primary and replica simulation."""

    def __init__(self) -> None:
        self._lock = threading.RLock()
        self.primary = DatabaseNode("primary-01", NodeRole.PRIMARY)
        self.replicas = [
            DatabaseNode("replica-01", NodeRole.REPLICA, weight=3),
            DatabaseNode("replica-02", NodeRole.REPLICA, weight=2),
            DatabaseNode("replica-03", NodeRole.REPLICA, weight=1),
        ]
        self.metrics = Metrics()
        self._idempotency: dict[str, DatabaseRecord] = {}
        self._next_id = 1
        self._round_robin = 0

    def write(
        self,
        customer: str,
        amount: float,
        idempotency_key: str,
        expected_version: int | None = None,
    ) -> DatabaseRecord:
        """All mutations are committed on the primary."""
        customer = customer.strip()

        if not customer or len(customer) > 100:
            raise ValidationError("Customer must contain 1-100 characters.")

        if not isinstance(amount, (int, float)) or isinstance(amount, bool):
            raise ValidationError("Amount must be numeric.")

        if not 0 < amount <= 1_000_000_000:
            raise ValidationError("Amount is outside the permitted range.")

        if not idempotency_key or len(idempotency_key) > 128:
            raise ValidationError("Invalid idempotency key.")

        started = time.perf_counter()

        with self._lock:
            existing = self._idempotency.get(idempotency_key)
            if existing:
                if existing.customer != customer or existing.amount != amount:
                    raise ValidationError(
                        "Idempotency key reused with different input."
                    )
                return existing

            if not self.primary.is_available():
                raise DatabaseError("Primary database is unavailable.")

            if expected_version is not None:
                if expected_version != self.primary.applied_version:
                    self.metrics.conflicts += 1
                    raise VersionConflict("Primary version has changed.")

            record = DatabaseRecord(
                record_id=self._next_id,
                customer=customer,
                amount=float(amount),
                version=self.primary.applied_version + 1,
            )

            self._next_id += 1
            self.primary.applied_version = record.version
            self.primary.data[record.record_id] = record
            self._idempotency[idempotency_key] = record
            self.metrics.writes += 1

        self.metrics.total_latency_ms += (
            time.perf_counter() - started
        ) * 1000

        logger.info("Committed record %s at version %s",
                    record.record_id, record.version)
        return record

    def replicate(self, replica_name: str | None = None) -> int:
        """
        Simulate replication by copying a consistent primary snapshot.

        A real deployment uses database-managed WAL/binlog replication.
        """
        with self._lock:
            selected = [
                r for r in self.replicas
                if replica_name is None or r.name == replica_name
            ]

            if not selected:
                raise ValidationError("Replica does not exist.")

            updated = 0

            for replica in selected:
                if replica.status == NodeStatus.OFFLINE:
                    continue

                replica.data = self.primary.data.copy()
                replica.applied_version = self.primary.applied_version
                replica.last_heartbeat = time.monotonic()
                updated += 1

            return updated

    def _choose_replica(self, minimum_version: int) -> DatabaseNode | None:
        """Weighted round-robin selection among eligible replicas."""
        eligible = [
            r for r in self.replicas
            if r.is_available() and r.applied_version >= minimum_version
        ]

        if not eligible:
            return None

        total_weight = sum(r.weight for r in eligible)
        self._round_robin = (self._round_robin + 1) % total_weight

        position = self._round_robin
        for replica in eligible:
            if position < replica.weight:
                return replica
            position -= replica.weight

        return eligible[-1]

    def read(
        self,
        record_id: int,
        consistency: Consistency = Consistency.EVENTUAL,
        max_lag_versions: int = 0,
        last_write_version: int = 0,
        allow_primary_fallback: bool = True,
    ) -> DatabaseRecord | None:
        """Route a read according to its consistency requirement."""
        if record_id <= 0:
            raise ValidationError("Record ID must be positive.")

        if max_lag_versions < 0 or last_write_version < 0:
            raise ValidationError("Version requirements cannot be negative.")

        started = time.perf_counter()

        with self._lock:
            primary_version = self.primary.applied_version

            if consistency == Consistency.STRONG:
                selected = None
                use_primary = True

            elif consistency == Consistency.READ_YOUR_WRITES:
                minimum_version = last_write_version
                selected = self._choose_replica(minimum_version)
                use_primary = selected is None

            elif consistency == Consistency.BOUNDED:
                minimum_version = max(
                    0, primary_version - max_lag_versions
                )
                selected = self._choose_replica(minimum_version)
                use_primary = selected is None

            else:
                selected = self._choose_replica(0)
                use_primary = selected is None

            if use_primary:
                if not allow_primary_fallback and consistency != Consistency.STRONG:
                    self.metrics.rejected_reads += 1
                    raise ReplicaUnavailable(
                        "No replica satisfies the requested consistency."
                    )

                if not self.primary.is_available():
                    self.metrics.rejected_reads += 1
                    raise DatabaseError("Primary is unavailable.")

                source = self.primary
                self.metrics.primary_reads += 1

                if consistency != Consistency.STRONG:
                    self.metrics.fallbacks += 1
            else:
                source = selected
                self.metrics.replica_reads += 1

            result = source.data.get(record_id)

            if result and result.version < primary_version:
                self.metrics.stale_reads += 1

            self.metrics.reads += 1

        self.metrics.total_latency_ms += (
            time.perf_counter() - started
        ) * 1000

        logger.info(
            "Read record=%s node=%s consistency=%s version=%s",
            record_id,
            source.name,
            consistency.value,
            result.version if result else None,
        )

        return result

    def set_node_status(
        self,
        node_name: str,
        status: NodeStatus,
    ) -> None:
        with self._lock:
            nodes = [self.primary, *self.replicas]
            for node in nodes:
                if node.name == node_name:
                    node.status = status
                    if status != NodeStatus.OFFLINE:
                        node.last_heartbeat = time.monotonic()
                    return

            raise ValidationError("Unknown database node.")

    def health_report(self) -> list[dict[str, Any]]:
        with self._lock:
            return [
                {
                    "name": node.name,
                    "role": node.role.value,
                    "status": node.status.value,
                    "version": node.applied_version,
                    "lag_versions": (
                        self.primary.applied_version - node.applied_version
                        if node.role == NodeRole.REPLICA else 0
                    ),
                    "available": node.is_available(),
                }
                for node in [self.primary, *self.replicas]
            ]


def run_tests(cluster: DatabaseCluster) -> None:
    """Executable checks for correctness and failure handling."""
    record = cluster.write(
        "Northwind Ltd",
        12500.50,
        "transaction-001",
    )

    # An identical retry must not duplicate the write.
    retry = cluster.write(
        "Northwind Ltd",
        12500.50,
        "transaction-001",
    )
    assert retry.record_id == record.record_id

    try:
        cluster.write("Different Customer", 100, "transaction-001")
        raise AssertionError("Conflicting idempotency key was accepted.")
    except ValidationError:
        pass

    # Strong reads must use the primary.
    strong = cluster.read(record.record_id, Consistency.STRONG)
    assert strong == record

    # Replicas initially have no copy of the latest record.
    eventual = cluster.read(record.record_id, Consistency.EVENTUAL)
    assert eventual is None

    cluster.replicate()

    eventual = cluster.read(record.record_id, Consistency.EVENTUAL)
    assert eventual == record

    bounded = cluster.read(
        record.record_id,
        Consistency.BOUNDED,
        max_lag_versions=0,
    )
    assert bounded == record

    read_your_writes = cluster.read(
        record.record_id,
        Consistency.READ_YOUR_WRITES,
        last_write_version=record.version,
    )
    assert read_your_writes == record

    # A replica failure must not stop writes.
    cluster.set_node_status("replica-01", NodeStatus.OFFLINE)
    second = cluster.write("Contoso", 4500, "transaction-002")
    assert second.version > record.version

    # A stale replica cannot satisfy a zero-lag bounded read.
    cluster.replicate("replica-02")

    try:
        cluster.read(
            second.record_id,
            Consistency.BOUNDED,
            max_lag_versions=0,
            allow_primary_fallback=False,
        )
    except ReplicaUnavailable:
        raise AssertionError("A synchronized replica should be available.")

    # Optimistic concurrency rejects an outdated version.
    try:
        cluster.write(
            "Conflict Customer",
            200,
            "transaction-003",
            expected_version=1,
        )
        raise AssertionError("Expected version conflict was not detected.")
    except VersionConflict:
        pass

    # Input validation.
    try:
        cluster.write("", 100, "invalid-001")
        raise AssertionError("Invalid customer was accepted.")
    except ValidationError:
        pass

    logger.info("All tests passed.")


def export_report(cluster: DatabaseCluster) -> None:
    report = {
        "metrics": cluster.metrics.report(),
        "nodes": cluster.health_report(),
        "generated_at": time.strftime(
            "%Y-%m-%dT%H:%M:%SZ", time.gmtime()
        ),
    }

    output = Path("read_write_optimization_report.json")
    temporary = output.with_suffix(".tmp")

    # Write and replace reduce the risk of exposing a partial report.
    temporary.write_text(
        json.dumps(report, indent=2),
        encoding="utf-8",
    )
    temporary.replace(output)

    logger.info("Report written to %s", output.resolve())


def main() -> None:
    cluster = DatabaseCluster()

    logger.info("Starting read/write workload separation simulation.")

    run_tests(cluster)

    # Demonstrate an independent reporting workload.
    for index in range(5):
        cluster.write(
            f"Customer-{index + 1}",
            random.randint(100, 5000),
            f"batch-{index + 1}",
        )

    cluster.replicate()

    for record_id in range(1, 7):
        cluster.read(
            record_id,
            Consistency.EVENTUAL,
        )

    logger.info("Node health: %s", cluster.health_report())
    logger.info("Workload metrics: %s", cluster.metrics.report())

    export_report(cluster)


if __name__ == "__main__":
    main()
