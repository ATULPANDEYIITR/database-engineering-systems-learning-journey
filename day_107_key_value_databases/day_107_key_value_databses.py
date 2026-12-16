#!/usr/bin/env python3
"""
Key-Value Database: Architecture and Access Patterns

Implements an independent in-memory key-value database supporting:
- SET, GET, DELETE, EXISTS
- Atomic insert-if-absent
- Compare-and-set
- TTL expiration
- Prefix-based key retrieval
- Pagination
- Thread-safe operations
- Input validation and error handling

Compatible with Python 3.10+.
"""

from __future__ import annotations

import threading
import time
from dataclasses import dataclass
from typing import Optional


@dataclass(frozen=True)
class Entry:
    value: str
    expires_at: Optional[float] = None


class KeyValueDatabase:
    def __init__(self, max_entries: int = 100_000):
        if not isinstance(max_entries, int) or isinstance(max_entries, bool):
            raise TypeError("max_entries must be an integer")
        if max_entries <= 0:
            raise ValueError("max_entries must be positive")

        self._data: dict[str, Entry] = {}
        self._max_entries = max_entries
        self._lock = threading.RLock()

    @staticmethod
    def _validate_key(key: str) -> None:
        if not isinstance(key, str):
            raise TypeError("Key must be a string")
        if not key or len(key) > 512:
            raise ValueError("Key must contain between 1 and 512 characters")
        if "\x00" in key:
            raise ValueError("Null characters are not allowed in keys")

    @staticmethod
    def _validate_value(value: str) -> None:
        if not isinstance(value, str):
            raise TypeError("Value must be a string")
        if len(value.encode("utf-8")) > 1_048_576:
            raise ValueError("Value exceeds the 1 MB limit")

    def _get_live_entry(self, key: str) -> Optional[Entry]:
        entry = self._data.get(key)

        if entry is not None and entry.expires_at is not None:
            if time.monotonic() >= entry.expires_at:
                del self._data[key]
                return None

        return entry

    def set(self, key: str, value: str, ttl: Optional[float] = None) -> None:
        self._validate_key(key)
        self._validate_value(value)

        if ttl is not None:
            if isinstance(ttl, bool) or not isinstance(ttl, (int, float)):
                raise TypeError("TTL must be numeric")
            if ttl <= 0:
                raise ValueError("TTL must be positive")

        with self._lock:
            existing = self._get_live_entry(key)

            if existing is None and len(self._data) >= self._max_entries:
                raise OverflowError("Database capacity reached")

            expires_at = time.monotonic() + ttl if ttl is not None else None
            self._data[key] = Entry(value, expires_at)

    def get(self, key: str) -> Optional[str]:
        self._validate_key(key)

        with self._lock:
            entry = self._get_live_entry(key)
            return entry.value if entry else None

    def delete(self, key: str) -> bool:
        self._validate_key(key)

        with self._lock:
            self._get_live_entry(key)
            return self._data.pop(key, None) is not None

    def exists(self, key: str) -> bool:
        self._validate_key(key)

        with self._lock:
            return self._get_live_entry(key) is not None

    def set_if_absent(
        self, key: str, value: str, ttl: Optional[float] = None
    ) -> bool:
        self._validate_key(key)
        self._validate_value(value)

        if ttl is not None:
            if isinstance(ttl, bool) or not isinstance(ttl, (int, float)):
                raise TypeError("TTL must be numeric")
            if ttl <= 0:
                raise ValueError("TTL must be positive")

        with self._lock:
            if self._get_live_entry(key) is not None:
                return False

            if len(self._data) >= self._max_entries:
                raise OverflowError("Database capacity reached")

            expires_at = time.monotonic() + ttl if ttl is not None else None
            self._data[key] = Entry(value, expires_at)
            return True

    def compare_and_set(
        self, key: str, expected: str, replacement: str
    ) -> bool:
        self._validate_key(key)
        self._validate_value(expected)
        self._validate_value(replacement)

        with self._lock:
            entry = self._get_live_entry(key)

            if entry is None or entry.value != expected:
                return False

            self._data[key] = Entry(replacement, entry.expires_at)
            return True

    def get_by_prefix(
        self, prefix: str, limit: int = 100, offset: int = 0
    ) -> list[tuple[str, str]]:
        if not isinstance(prefix, str):
            raise TypeError("Prefix must be a string")
        if isinstance(limit, bool) or not isinstance(limit, int) or limit < 0:
            raise ValueError("Limit must be a non-negative integer")
        if isinstance(offset, bool) or not isinstance(offset, int) or offset < 0:
            raise ValueError("Offset must be a non-negative integer")

        with self._lock:
            now = time.monotonic()

            expired = [
                key for key, entry in self._data.items()
                if entry.expires_at is not None and entry.expires_at <= now
            ]

            for key in expired:
                del self._data[key]

            matching_keys = sorted(
                key for key in self._data if key.startswith(prefix)
            )

            selected = matching_keys[offset:offset + limit]

            return [(key, self._data[key].value) for key in selected]

    def count(self) -> int:
        with self._lock:
            now = time.monotonic()

            expired = [
                key for key, entry in self._data.items()
                if entry.expires_at is not None and entry.expires_at <= now
            ]

            for key in expired:
                del self._data[key]

            return len(self._data)

    def clear(self) -> None:
        with self._lock:
            self._data.clear()


def run_tests() -> None:
    db = KeyValueDatabase(max_entries=1000)

    db.set("user:101", "Alice")
    db.set("user:102", "Bob")

    assert db.get("user:101") == "Alice"
    assert db.get("missing") is None
    assert db.exists("user:102")

    assert db.set_if_absent("user:101", "Charlie") is False
    assert db.set_if_absent("user:103", "Charlie") is True

    assert db.compare_and_set("user:101", "Alice", "Updated Alice")
    assert not db.compare_and_set("user:101", "Alice", "Another Value")

    db.set("session:101", "active", ttl=0.1)
    assert db.exists("session:101")

    time.sleep(0.15)
    assert not db.exists("session:101")

    users = db.get_by_prefix("user:", limit=10)
    assert len(users) == 3

    assert db.delete("user:102")
    assert not db.exists("user:102")

    print("All tests passed.")
    print("Remaining entries:", db.count())


def main() -> None:
    run_tests()

    database = KeyValueDatabase()

    database.set("product:1", "Laptop")
    database.set("product:2", "Keyboard")
    database.set("config:theme", "dark")

    print("\nKey-value database demonstration")

    print("GET product:1:", database.get("product:1"))
    print("EXISTS product:2:", database.exists("product:2"))
    print("PREFIX product:", database.get_by_prefix("product:"))
    print("TOTAL ENTRIES:", database.count())


if __name__ == "__main__":
    main()
