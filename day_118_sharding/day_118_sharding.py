#!/usr/bin/env python3
"""Day 118: Sharding. Route tenants deterministically, compare key distribution and understand hot keys and rebalancing."""
from __future__ import annotations

import hashlib
from collections import Counter
def shard(key,n=4):
 h=int.from_bytes(hashlib.sha256(key.encode()).digest()[:8],"big")
 return h%n
counts=Counter(shard(f"tenant-{i:04d}") for i in range(1000))
print("Distribution:",{f"shard-{i}":counts[i] for i in range(4)})
print("Enterprise tenant route:",shard("tenant-enterprise"))
print("Balanced tenant counts do not guarantee balanced request volume.")
