#!/usr/bin/env python3
"""
Transaction Engineering Project
Design and test concurrent transaction workloads.

Models:
- Atomic financial transfers
- Concurrent transaction execution
- Account-level locking
- Optimistic version validation
- Deadlock-safe lock ordering
- Transaction rollback
- Retry handling
- Consistency and isolation testing
- Workload performance measurement

Python 3.10+
Standard library only.
"""

from __future__ import annotations

import random
import threading
import time
import uuid
from collections import Counter
from dataclasses import dataclass, field
from decimal import Decimal
from enum import Enum
from typing import Optional


class TransactionStatus(Enum):
    PENDING = "PENDING"
    COMMITTED = "COMMITTED"
    ROLLED_BACK = "ROLLED_BACK"
    FAILED = "FAILED"


class TransactionError(Exception):
    pass


class InsufficientFunds(TransactionError):
    pass


class AccountNotFound(TransactionError):
    pass


class ConcurrentModification(TransactionError):
    pass


@dataclass
class Account:
    account_id: str
    balance: Decimal
    version: int = 0
    lock: threading.RLock = field(default_factory=threading.RLock)


@dataclass
class TransactionRecord:
    transaction_id: str
    source: str
    destination: str
    amount: Decimal
    status: TransactionStatus
    started_at: float
    completed_at: Optional[float] = None
    error: Optional[str] = None
    retries: int = 0

    @property
    def duration_ms(self) -> float:
        if self.completed_at is None:
            return 0.0
        return (self.completed_at - self.started_at) * 1000


class TransactionEngine:
    def __init__(self, accounts: list[Account]):
        if not accounts:
            raise ValueError("At least one account is required")

        self.accounts = {account.account_id: account for account in accounts}

        if len(self.accounts) != len(accounts):
            raise ValueError("Duplicate account identifiers")

        self.records: list[TransactionRecord] = []
        self.records_lock = threading.Lock()
        self.committed_total = Decimal("0")

    @staticmethod
    def validate_amount(amount: Decimal) -> None:
        if not isinstance(amount, Decimal):
            raise TypeError("Amount must be Decimal")

        if not amount.is_finite() or amount <= 0:
            raise ValueError("Amount must be finite and positive")

        if amount.as_tuple().exponent < -2:
            raise ValueError("Maximum precision is two decimal places")

    def get_account(self, account_id: str) -> Account:
        account = self.accounts.get(account_id)
        if account is None:
            raise AccountNotFound(account_id)
        return account

    def transfer(
        self,
        source_id: str,
        destination_id: str,
        amount: Decimal,
        retries: int = 3,
    ) -> TransactionRecord:

        self.validate_amount(amount)

        if source_id == destination_id:
            raise ValueError("Source and destination must differ")

        if retries < 0:
            raise ValueError("Retries cannot be negative")

        source = self.get_account(source_id)
        destination = self.get_account(destination_id)

        record = TransactionRecord(
            transaction_id=str(uuid.uuid4()),
            source=source_id,
            destination=destination_id,
            amount=amount,
            status=TransactionStatus.PENDING,
            started_at=time.perf_counter(),
        )

        for attempt in range(retries + 1):
            record.retries = attempt

            # Global lock ordering prevents circular lock dependencies.
            first, second = sorted(
                [source, destination],
                key=lambda account: account.account_id,
            )

            try:
                with first.lock:
                    with second.lock:
                        source_version = source.version
                        destination_version = destination.version

                        if source.balance < amount:
                            raise InsufficientFunds(source_id)

                        # Stage changes before applying them.
                        new_source = source.balance - amount
                        new_destination = destination.balance + amount

                        if source.version != source_version:
                            raise ConcurrentModification(source_id)

                        if destination.version != destination_version:
                            raise ConcurrentModification(destination_id)

                        source.balance = new_source
                        destination.balance = new_destination

                        source.version += 1
                        destination.version += 1

                        record.status = TransactionStatus.COMMITTED
                        self.committed_total += amount

                break

            except ConcurrentModification as exc:
                if attempt == retries:
                    record.status = TransactionStatus.FAILED
                    record.error = str(exc)
                else:
                    time.sleep(random.uniform(0.0001, 0.002))

            except (InsufficientFunds, TransactionError, ValueError) as exc:
                record.status = TransactionStatus.ROLLED_BACK
                record.error = str(exc)
                break

            except Exception as exc:
                record.status = TransactionStatus.FAILED
                record.error = f"Unexpected error: {exc}"
                break

        record.completed_at = time.perf_counter()

        with self.records_lock:
            self.records.append(record)

        return record

    def snapshot(self) -> dict[str, Decimal]:
        """Acquire every account lock for a consistent snapshot."""
        ordered = sorted(
            self.accounts.values(),
            key=lambda account: account.account_id,
        )

        for account in ordered:
            account.lock.acquire()

        try:
            return {
                account.account_id: account.balance
                for account in ordered
            }
        finally:
            for account in reversed(ordered):
                account.lock.release()

    def validate_invariants(
        self,
        expected_total: Decimal,
    ) -> bool:
        balances = self.snapshot()

        if any(balance < 0 for balance in balances.values()):
            raise AssertionError("Negative account balance detected")

        actual_total = sum(balances.values(), Decimal("0"))

        if actual_total != expected_total:
            raise AssertionError(
                f"Balance mismatch: expected {expected_total}, "
                f"found {actual_total}"
            )

        return True

    def report(self) -> None:
        with self.records_lock:
            records = list(self.records)

        counts = Counter(record.status.value for record in records)
        durations = [record.duration_ms for record in records]

        print("\nTRANSACTION WORKLOAD REPORT")
        print("=" * 55)
        print(f"Total transactions: {len(records)}")

        for status in TransactionStatus:
            print(f"{status.value}: {counts[status.value]}")

        if durations:
            print(f"Average latency: {sum(durations) / len(durations):.3f} ms")
            print(f"Maximum latency: {max(durations):.3f} ms")

        print("\nACCOUNT BALANCES")

        for account_id, balance in sorted(self.snapshot().items()):
            print(f"{account_id}: {balance:.2f}")

        print("\nTRANSACTION ERRORS")

        for record in records:
            if record.error:
                print(
                    f"{record.transaction_id[:8]} "
                    f"{record.status.value}: {record.error}"
                )


def run_concurrent_workload(
    engine: TransactionEngine,
    transaction_count: int = 1000,
    worker_count: int = 12,
) -> None:

    if transaction_count <= 0 or worker_count <= 0:
        raise ValueError("Workload parameters must be positive")

    account_ids = list(engine.accounts)
    expected_total = sum(
        (account.balance for account in engine.accounts.values()),
        Decimal("0"),
    )

    tasks = []
    random_generator = random.Random(42)

    for _ in range(transaction_count):
        source, destination = random_generator.sample(account_ids, 2)
        amount = Decimal(
            random_generator.randint(1, 5000)
        ) / Decimal("100")

        tasks.append((source, destination, amount))

    start = time.perf_counter()

    def worker(task: tuple[str, str, Decimal]) -> None:
        source, destination, amount = task
        engine.transfer(source, destination, amount)

    with threading.Semaphore(worker_count):
        from concurrent.futures import ThreadPoolExecutor

        with ThreadPoolExecutor(max_workers=worker_count) as executor:
            list(executor.map(worker, tasks))

    elapsed = time.perf_counter() - start

    engine.validate_invariants(expected_total)

    print("\nWORKLOAD EXECUTION")
    print(f"Transactions submitted: {transaction_count}")
    print(f"Workers: {worker_count}")
    print(f"Elapsed time: {elapsed:.4f} seconds")
    print(
        f"Throughput: {transaction_count / elapsed:.2f} "
        "transactions/second"
    )


def run_tests() -> None:
    accounts = [
        Account("ACC-001", Decimal("10000.00")),
        Account("ACC-002", Decimal("10000.00")),
        Account("ACC-003", Decimal("10000.00")),
        Account("ACC-004", Decimal("10000.00")),
    ]

    engine = TransactionEngine(accounts)
    initial_total = Decimal("40000.00")

    # Fundamental transaction test.
    result = engine.transfer(
        "ACC-001",
        "ACC-002",
        Decimal("100.00"),
    )

    assert result.status == TransactionStatus.COMMITTED

    # Insufficient funds must not modify either account.
    before = engine.snapshot()

    failed = engine.transfer(
        "ACC-001",
        "ACC-002",
        Decimal("999999.00"),
    )

    assert failed.status == TransactionStatus.ROLLED_BACK
    assert engine.snapshot() == before

    # Invalid transaction amount.
    try:
        engine.transfer(
            "ACC-001",
            "ACC-002",
            Decimal("-10.00"),
        )
        raise AssertionError("Negative amount was accepted")
    except ValueError:
        pass

    # Concurrent transfers with invariant verification.
    run_concurrent_workload(
        engine,
        transaction_count=1000,
        worker_count=12,
    )

    engine.validate_invariants(initial_total)

    # Same-account transfer must be rejected.
    try:
        engine.transfer(
            "ACC-001",
            "ACC-001",
            Decimal("10.00"),
        )
        raise AssertionError("Self-transfer was accepted")
    except ValueError:
        pass

    engine.report()
    print("\nALL TRANSACTION TESTS PASSED")


if __name__ == "__main__":
    run_tests()
