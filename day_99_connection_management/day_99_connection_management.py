from __future__ import annotations

import asyncio
import logging
import random
import threading
import time
import uuid
from collections import deque
from contextlib import contextmanager
from dataclasses import dataclass, field
from enum import Enum
from typing import Callable, Optional


logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
)
logger = logging.getLogger("connection_manager")


class ConnectionError(Exception):
    pass


class PoolExhaustedError(ConnectionError):
    pass


class ConnectionClosedError(ConnectionError):
    pass


class ConnectionState(Enum):
    IDLE = "idle"
    IN_USE = "in_use"
    CLOSED = "closed"


@dataclass
class PoolConfig:
    min_size: int = 2
    max_size: int = 5
    acquire_timeout: float = 2.0
    idle_timeout: float = 60.0
    max_lifetime: float = 300.0
    validation_interval: float = 30.0

    def __post_init__(self):
        if self.min_size < 0:
            raise ValueError("Minimum pool size cannot be negative")
        if self.max_size < 1:
            raise ValueError("Maximum pool size must be positive")
        if self.min_size > self.max_size:
            raise ValueError("Minimum size exceeds maximum size")
        if self.acquire_timeout <= 0:
            raise ValueError("Acquire timeout must be positive")


@dataclass
class Connection:
    connection_id: str = field(default_factory=lambda: str(uuid.uuid4()))
    created_at: float = field(default_factory=time.monotonic)
    last_used: float = field(default_factory=time.monotonic)
    state: ConnectionState = ConnectionState.IDLE
    healthy: bool = True
    usage_count: int = 0

    def validate(self) -> bool:
        return (
            self.healthy
            and self.state != ConnectionState.CLOSED
        )

    def execute(self, query: str) -> dict:
        if self.state != ConnectionState.IN_USE:
            raise ConnectionClosedError(
                "Connection is not checked out"
            )

        if not self.validate():
            raise ConnectionClosedError(
                "Connection failed health validation"
            )

        if not query or not query.strip():
            raise ValueError("Query cannot be empty")

        self.usage_count += 1
        self.last_used = time.monotonic()

        return {
            "connection_id": self.connection_id,
            "query": query,
            "execution": "successful",
            "usage_count": self.usage_count,
        }

    def close(self):
        self.state = ConnectionState.CLOSED
        self.healthy = False


@dataclass
class PoolMetrics:
    total_created: int = 0
    total_closed: int = 0
    successful_acquisitions: int = 0
    failed_acquisitions: int = 0
    total_wait_time: float = 0.0
    active_peak: int = 0


class ConnectionPool:
    def __init__(
        self,
        config: PoolConfig,
        connection_factory: Callable[[], Connection] = Connection,
    ):
        self.config = config
        self.connection_factory = connection_factory
        self._idle = deque()
        self._active = {}
        self._condition = threading.Condition()
        self._closed = False
        self.metrics = PoolMetrics()
        self._total = 0

        for _ in range(config.min_size):
            connection = self._create_connection()
            self._idle.append(connection)

    def _create_connection(self) -> Connection:
        connection = self.connection_factory()
        self._total += 1
        self.metrics.total_created += 1
        logger.debug("Created connection %s", connection.connection_id)
        return connection

    def _is_expired(self, connection: Connection) -> bool:
        now = time.monotonic()

        return (
            now - connection.created_at > self.config.max_lifetime
            or now - connection.last_used > self.config.idle_timeout
        )

    def _discard(self, connection: Connection):
        if connection.state != ConnectionState.CLOSED:
            connection.close()
            self._total -= 1
            self.metrics.total_closed += 1

    def _replenish(self):
        while (
            self._total < self.config.min_size
            and self._total < self.config.max_size
        ):
            self._idle.append(self._create_connection())

    def acquire(self) -> Connection:
        start = time.monotonic()
        deadline = start + self.config.acquire_timeout

        with self._condition:
            while True:
                if self._closed:
                    raise ConnectionClosedError("Pool is closed")

                while self._idle:
                    connection = self._idle.popleft()

                    if self._is_expired(connection) or not connection.validate():
                        self._discard(connection)
                        continue

                    connection.state = ConnectionState.IN_USE
                    connection.last_used = time.monotonic()
                    self._active[connection.connection_id] = connection

                    self.metrics.successful_acquisitions += 1
                    self.metrics.total_wait_time += (
                        time.monotonic() - start
                    )
                    self.metrics.active_peak = max(
                        self.metrics.active_peak,
                        len(self._active),
                    )

                    return connection

                if self._total < self.config.max_size:
                    connection = self._create_connection()
                    connection.state = ConnectionState.IN_USE
                    self._active[connection.connection_id] = connection

                    self.metrics.successful_acquisitions += 1
                    self.metrics.total_wait_time += (
                        time.monotonic() - start
                    )
                    self.metrics.active_peak = max(
                        self.metrics.active_peak,
                        len(self._active),
                    )

                    return connection

                remaining = deadline - time.monotonic()

                if remaining <= 0:
                    self.metrics.failed_acquisitions += 1
                    raise PoolExhaustedError(
                        "Connection acquisition timed out"
                    )

                self._condition.wait(remaining)

    def release(self, connection: Connection):
        with self._condition:
            tracked = self._active.pop(
                connection.connection_id, None
            )

            if tracked is None:
                raise ConnectionError(
                    "Connection does not belong to active pool"
                )

            if self._closed or not connection.validate():
                self._discard(connection)
            elif self._is_expired(connection):
                self._discard(connection)
            else:
                connection.state = ConnectionState.IDLE
                connection.last_used = time.monotonic()
                self._idle.append(connection)

            if not self._closed:
                self._replenish()

            self._condition.notify()

    @contextmanager
    def connection(self):
        conn = self.acquire()
        try:
            yield conn
        finally:
            self.release(conn)

    def invalidate(self, connection_id: str):
        with self._condition:
            connection = self._active.get(connection_id)

            if connection is None:
                for candidate in self._idle:
                    if candidate.connection_id == connection_id:
                        candidate.healthy = False
                        return
                raise ConnectionError("Connection not found")

            connection.healthy = False

    def maintenance(self):
        with self._condition:
            if self._closed:
                return

            retained = deque()

            while self._idle:
                connection = self._idle.popleft()

                if (
                    self._is_expired(connection)
                    or not connection.validate()
                ):
                    self._discard(connection)
                else:
                    retained.append(connection)

            self._idle = retained
            self._replenish()
            self._condition.notify_all()

    def statistics(self) -> dict:
        with self._condition:
            return {
                "total": self._total,
                "idle": len(self._idle),
                "active": len(self._active),
                "maximum": self.config.max_size,
                "minimum": self.config.min_size,
                "metrics": {
                    "created": self.metrics.total_created,
                    "closed": self.metrics.total_closed,
                    "successful_acquisitions":
                        self.metrics.successful_acquisitions,
                    "failed_acquisitions":
                        self.metrics.failed_acquisitions,
                    "peak_active": self.metrics.active_peak,
                    "average_wait_seconds": (
                        self.metrics.total_wait_time
                        / self.metrics.successful_acquisitions
                        if self.metrics.successful_acquisitions
                        else 0.0
                    ),
                },
            }

    def close(self):
        with self._condition:
            if self._closed:
                return

            self._closed = True

            for connection in self._idle:
                self._discard(connection)

            self._idle.clear()

            # Active connections are closed when their owners release them.
            for connection in self._active.values():
                connection.healthy = False

            self._condition.notify_all()


class ConnectionManager:
    def __init__(self):
        self.pools = {}

    def register_pool(
        self,
        name: str,
        config: PoolConfig,
    ):
        if not name or name in self.pools:
            raise ValueError("Invalid or duplicate pool name")

        self.pools[name] = ConnectionPool(config)

    def get_pool(self, name: str) -> ConnectionPool:
        if name not in self.pools:
            raise KeyError(f"Unknown pool: {name}")
        return self.pools[name]

    def close_all(self):
        for pool in self.pools.values():
            pool.close()


def simulate_concurrent_work(pool: ConnectionPool, worker_id: int):
    try:
        with pool.connection() as connection:
            result = connection.execute(
                f"SELECT worker_{worker_id}"
            )
            logger.info("Worker result: %s", result)
            time.sleep(random.uniform(0.05, 0.15))

    except PoolExhaustedError as exc:
        logger.warning("Worker %s rejected: %s", worker_id, exc)

    except ConnectionError as exc:
        logger.error("Worker %s failed: %s", worker_id, exc)


async def async_connection_demo():
    semaphore = asyncio.Semaphore(3)

    async def task(task_id: int):
        async with semaphore:
            await asyncio.sleep(0.05)
            return {
                "task": task_id,
                "status": "completed",
            }

    results = await asyncio.gather(
        *(task(i) for i in range(6)),
        return_exceptions=True,
    )

    return results


def run_tests():
    config = PoolConfig(
        min_size=1,
        max_size=2,
        acquire_timeout=0.2,
        idle_timeout=60,
        max_lifetime=300,
    )

    pool = ConnectionPool(config)

    with pool.connection() as connection:
        result = connection.execute("SELECT 1")
        assert result["execution"] == "successful"

    assert pool.statistics()["idle"] == 1

    first = pool.acquire()
    second = pool.acquire()

    try:
        try:
            pool.acquire()
            raise AssertionError("Pool exhaustion was not detected")
        except PoolExhaustedError:
            pass
    finally:
        pool.release(first)
        pool.release(second)

    assert pool.statistics()["active"] == 0

    try:
        with pool.connection() as connection:
            connection.execute("")
        raise AssertionError("Empty query was accepted")
    except ValueError:
        pass

    pool.close()

    try:
        pool.acquire()
        raise AssertionError("Closed pool accepted acquisition")
    except ConnectionClosedError:
        pass

    print("All connection-pool tests passed.")


def main():
    manager = ConnectionManager()

    manager.register_pool(
        "application_database",
        PoolConfig(
            min_size=2,
            max_size=5,
            acquire_timeout=1.0,
            idle_timeout=60,
            max_lifetime=300,
        ),
    )

    pool = manager.get_pool("application_database")

    try:
        threads = [
            threading.Thread(
                target=simulate_concurrent_work,
                args=(pool, worker_id),
            )
            for worker_id in range(10)
        ]

        for thread in threads:
            thread.start()

        for thread in threads:
            thread.join()

        pool.maintenance()

        print("\nConnection pool statistics:")
        for key, value in pool.statistics().items():
            print(f"{key}: {value}")

        print("\nAsynchronous task demonstration:")
        print(asyncio.run(async_connection_demo()))

        run_tests()

    finally:
        manager.close_all()


if __name__ == "__main__":
    main()
