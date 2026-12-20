#!/usr/bin/env python3
"""Day 110: MongoDB Indexing. Compare collection scans with secondary and compound indexes; interpret selectivity and index maintenance costs."""
from __future__ import annotations

from collections import defaultdict
from time import perf_counter
rows=[{"id":i,"category":["laptop","phone","chair"][i%3],"price":10000+(i*137)%90000} for i in range(30000)]
idx=defaultdict(list)
for r in rows:idx[r["category"]].append(r["id"])
for category in ("laptop","phone","chair"):
 t=perf_counter();scan=[r["id"] for r in rows if r["category"]==category];a=(perf_counter()-t)*1000
 t=perf_counter();hits=idx[category];b=(perf_counter()-t)*1000
 assert set(scan)==set(hits)
 print(category,"rows",len(hits),"scan_ms",round(a,3),"index_ms",round(b,3))
compound=sorted((r["category"],r["price"],r["id"]) for r in rows)
print("Compound range matches:",sum(c=="laptop" and 20000<=p<=50000 for c,p,_ in compound))
