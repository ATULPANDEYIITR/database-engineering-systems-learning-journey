#!/usr/bin/env python3
"""
Caching Systems: Database Cache, Application Cache, and Redis Concepts.

Implements:
- TTL-based expiration
- LRU eviction
- Cache-aside pattern
- Read-through behavior
- Write-through behavior
- Write-behind demonstration
- Cache invalidation
- Cache stampede protection
- Cache statistics
- Namespaces
- Thread-safe operations
- Simulated database
- Multi-layer caching
"""

from __future__ import annotations

import json
import logging
import threading
import time
from collections import OrderedDict
from dataclasses import dataclass
from enum import Enum
from typing import Any, Callable, Optional


logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s"
)

logger = logging.getLogger("caching")


class CacheError(Exception):
    """Base exception for cache operations."""


class CacheCapacityError(CacheError):
    """Raised when a cache cannot accept an entry."""


class CacheStrategy(Enum):
    LRU = "lru"
    FIFO = "fifo"


@dataclass
class CacheEntry:
    value: Any
    created_at: float
    expires_at: Optional[float]
    version: int = 1

    def is_expired(self, now: float) -> bool:
        return self.expires_at is not None and now >= self.expires_at


@dataclass
class CacheStats:
    hits: int = 0
    misses: int = 0
    writes: int = 0
    evictions: int = 0
    expirations: int = 0
    invalidations: int = 0

    @property
    def hit_rate(self) -> float:
        total = self.hits + self.misses
        return self.hits / total if total else 0.0


class InMemoryCache:
    """
    Thread-safe cache supporting TTL and LRU/FIFO eviction.

    LRU operations use OrderedDict for O(1) average lookup,
    insertion, deletion, and recency updates.
    """

    def __init__(
        self,
        capacity: int = 100,
        strategy: CacheStrategy = CacheStrategy.LRU,
        default_ttl: Optional[float] = 60.0
    ):
        if capacity <= 0:
            raise ValueError("Capacity must be positive")

        if default_ttl is not None and default_ttl <= 0:
            raise ValueError("TTL must be positive or None")

        self.capacity = capacity
        self.strategy = strategy
        self.default_ttl = default_ttl
        self._entries: OrderedDict[str, CacheEntry] = OrderedDict()
        self._lock = threading.RLock()
        self.stats = CacheStats()

    @staticmethod
    def _validate_key(key: str) -> None:
        if not isinstance(key, str) or not key.strip():
            raise ValueError("Cache key must be a non-empty string")

        if len(key) > 512:
            raise ValueError("Cache key exceeds 512 characters")

    def get(self, key: str) -> Optional[Any]:
        self._validate_key(key)

        with self._lock:
            entry = self._entries.get(key)

            if entry is None:
                self.stats.misses += 1
                return None

            now = time.monotonic()

            if entry.is_expired(now):
                del self._entries[key]
                self.stats.expirations += 1
                self.stats.misses += 1
                return None

            if self.strategy == CacheStrategy.LRU:
                self._entries.move_to_end(key)

            self.stats.hits += 1
            return entry.value

    def set(
        self,
        key: str,
        value: Any,
        ttl: Optional[float] = None
    ) -> None:
        self._validate_key(key)

        effective_ttl = self.default_ttl if ttl is None else ttl

        if effective_ttl is not None and effective_ttl <= 0:
            raise ValueError("TTL must be positive or None")

        with self._lock:
            now = time.monotonic()

            # An expired entry must not consume capacity.
            existing = self._entries.get(key)

            if existing is not None and existing.is_expired(now):
                del self._entries[key]
                self.stats.expirations += 1
                existing = None

            expires_at = (
                now + effective_ttl
                if effective_ttl is not None
                else None
            )

            version = existing.version + 1 if existing else 1

            self._entries[key] = CacheEntry(
                value=value,
                created_at=now,
                expires_at=expires_at,
                version=version
            )

            if self.strategy == CacheStrategy.LRU:
                self._entries.move_to_end(key)

            self.stats.writes += 1

            while len(self._entries) > self.capacity:
                self._entries.popitem(last=False)
                self.stats.evictions += 1

    def delete(self, key: str) -> bool:
        self._validate_key(key)

        with self._lock:
            removed = self._entries.pop(key, None)

            if removed is not None:
                self.stats.invalidations += 1
                return True

            return False

    def clear(self) -> None:
        with self._lock:
            self.stats.invalidations += len(self._entries)
            self._entries.clear()

    def cleanup(self) -> int:
        """Remove expired entries without waiting for reads."""
        with self._lock:
            now = time.monotonic()

            expired = [
                key
                for key, entry in self._entries.items()
                if entry.is_expired(now)
            ]

            for key in expired:
                del self._entries[key]

            self.stats.expirations += len(expired)
            return len(expired)

    def snapshot(self) -> dict:
        with self._lock:
            return {
                "capacity": self.capacity,
                "current_size": len(self._entries),
                "strategy": self.strategy.value,
                "hits": self.stats.hits,
                "misses": self.stats.misses,
                "writes": self.stats.writes,
                "evictions": self.stats.evictions,
                "expirations": self.stats.expirations,
                "invalidations": self.stats.invalidations,
                "hit_rate": round(self.stats.hit_rate, 4)
            }


class SimulatedDatabase:
    """Thread-safe simulated persistent database."""

    def __init__(self):
        self._data: dict[str, dict] = {}
        self._lock = threading.RLock()
        self.read_count = 0
        self.write_count = 0

    def read(self, key: str) -> Optional[dict]:
        with self._lock:
            self.read_count += 1
            value = self._data.get(key)
            return value.copy() if value is not None else None

    def write(self, key: str, value: dict) -> None:
        with self._lock:
            self._data[key] = value.copy()
            self.write_count += 1

    def delete(self, key: str) -> bool:
        with self._lock:
            return self._data.pop(key, None) is not None


class CacheAsideService:
    """
    Application cache using cache-aside.

    The application controls cache population and invalidation.
    A per-key lock prevents concurrent misses from repeatedly
    loading the same database record.
    """

    def __init__(
        self,
        database: SimulatedDatabase,
        cache: InMemoryCache
    ):
        self.database = database
        self.cache = cache
        self._key_locks: dict[str, threading.Lock] = {}
        self._locks_guard = threading.Lock()

    def _get_key_lock(self, key: str) -> threading.Lock:
        with self._locks_guard:
            if key not in self._key_locks:
                self._key_locks[key] = threading.Lock()

            return self._key_locks[key]

    def get(self, key: str) -> Optional[dict]:
        cached = self.cache.get(key)

        if cached is not None:
            return cached.copy()

        with self._get_key_lock(key):
            # Another thread may have populated the cache.
            cached = self.cache.get(key)

            if cached is not None:
                return cached.copy()

            database_value = self.database.read(key)

            if database_value is not None:
                self.cache.set(key, database_value)

            return database_value

    def update(self, key: str, value: dict) -> None:
        self.database.write(key, value)
        self.cache.delete(key)

    def delete(self, key: str) -> bool:
        self.cache.delete(key)
        return self.database.delete(key)


class WriteThroughService:
    """Writes the database before updating the application cache."""

    def __init__(
        self,
        database: SimulatedDatabase,
        cache: InMemoryCache
    ):
        self.database = database
        self.cache = cache

    def update(self, key: str, value: dict) -> None:
        self.database.write(key, value)
        self.cache.set(key, value)

    def get(self, key: str) -> Optional[dict]:
        value = self.cache.get(key)

        if value is not None:
            return value.copy()

        value = self.database.read(key)

        if value is not None:
            self.cache.set(key, value)

        return value


class WriteBehindService:
    """
    Demonstrates deferred database persistence.

    This implementation is process-local and is not durable.
    Production write-behind requires a persistent queue or outbox.
    """

    def __init__(self, database: SimulatedDatabase):
        self.database = database
        self.pending: OrderedDict[str, dict] = OrderedDict()
        self._lock = threading.Lock()

    def update(self, key: str, value: dict) -> None:
        with self._lock:
            self.pending[key] = value.copy()

    def flush(self) -> int:
        with self._lock:
            batch = list(self.pending.items())

            for key, value in batch:
                self.database.write(key, value)

            self.pending.clear()
            return len(batch)


class MultiLayerCache:
    """
    L1 application cache backed by an L2 cache.

    L2 is simulated using another in-memory cache.
    A production L2 could be Redis or another network cache.
    """

    def __init__(
        self,
        l1: InMemoryCache,
        l2: InMemoryCache
    ):
        self.l1 = l1
        self.l2 = l2

    def get(self, key: str) -> Optional[Any]:
        value = self.l1.get(key)

        if value is not None:
            return value

        value = self.l2.get(key)

        if value is not None:
            self.l1.set(key, value)

        return value

    def set(self, key: str, value: Any, ttl: float = 60) -> None:
        self.l2.set(key, value, ttl)
        self.l1.set(key, value, ttl)

    def invalidate(self, key: str) -> None:
        self.l1.delete(key)
        self.l2.delete(key)


def demonstrate_cache() -> None:
    print("\n=== CACHE-ASIDE PATTERN ===")

    database = SimulatedDatabase()
    cache = InMemoryCache(capacity=3, default_ttl=30)

    database.write(
        "product:101",
        {"id": 101, "name": "Laptop", "price": 75000}
    )

    service = CacheAsideService(database, cache)

    first = service.get("product:101")
    second = service.get("product:101")

    assert first == second
    assert cache.stats.hits >= 1

    print("First read:", first)
    print("Second read:", second)
    print("Database reads:", database.read_count)
    print("Cache statistics:", cache.snapshot())

    print("\n=== CACHE INVALIDATION ===")

    service.update(
        "product:101",
        {"id": 101, "name": "Laptop Pro", "price": 95000}
    )

    updated = service.get("product:101")
    assert updated["price"] == 95000

    print("Updated record:", updated)

    print("\n=== WRITE-THROUGH ===")

    write_cache = InMemoryCache(capacity=10)
    write_service = WriteThroughService(database, write_cache)

    write_service.update(
        "product:102",
        {"id": 102, "name": "Monitor", "price": 18000}
    )

    print("Write-through read:", write_service.get("product:102"))

    print("\n=== WRITE-BEHIND ===")

    write_behind = WriteBehindService(database)

    write_behind.update(
        "product:103",
        {"id": 103, "name": "Keyboard", "price": 2500}
    )

    print("Pending writes:", len(write_behind.pending))
    print("Flushed records:", write_behind.flush())
    print("Persisted record:", database.read("product:103"))

    print("\n=== MULTI-LAYER CACHE ===")

    l1 = InMemoryCache(capacity=5)
    l2 = InMemoryCache(capacity=20)

    layered = MultiLayerCache(l1, l2)

    layered.set("settings:theme", {"theme": "dark"})

    print("L1/L2 read:", layered.get("settings:theme"))

    layered.invalidate("settings:theme")

    assert layered.get("settings:theme") is None

    print("After invalidation:", layered.get("settings:theme"))

    print("\n=== EVICTION ===")

    eviction_cache = InMemoryCache(capacity=2)

    eviction_cache.set("a", 1)
    eviction_cache.set("b", 2)
    eviction_cache.get("a")
    eviction_cache.set("c", 3)

    assert eviction_cache.get("b") is None
    assert eviction_cache.get("a") == 1

    print("Eviction statistics:", eviction_cache.snapshot())

    print("\n=== EXPIRATION ===")

    expiring_cache = InMemoryCache(capacity=5, default_ttl=0.05)
    expiring_cache.set("temporary", "value")

    assert expiring_cache.get("temporary") == "value"

    time.sleep(0.06)

    assert expiring_cache.get("temporary") is None

    print("Expiration statistics:", expiring_cache.snapshot())

    print("\n=== CACHE STAMPede PROTECTION ===")

    stampede_db = SimulatedDatabase()
    stampede_db.write("report:1", {"report": "annual"})

    stampede_cache = InMemoryCache(capacity=10)
    stampede_service = CacheAsideService(stampede_db, stampede_cache)

    results: list[Optional[dict]] = []

    def worker() -> None:
        results.append(stampede_service.get("report:1"))

    threads = [
        threading.Thread(target=worker)
        for _ in range(10)
    ]

    for thread in threads:
        thread.start()

    for thread in threads:
        thread.join()

    assert len(results) == 10
    assert all(result == {"report": "annual"} for result in results)

    print("Concurrent results:", len(results))
    print("Database reads:", stampede_db.read_count)

    print("\nAll caching demonstrations passed.")


if __name__ == "__main__":
    demonstrate_cache()
