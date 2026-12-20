#!/usr/bin/env python3
"""Day 117: Replication. Trace a leader write through a log, measure follower lag and demonstrate stale reads and catch-up."""
from __future__ import annotations

log=[];stock=10;replicas={"f1":{"seq":0,"stock":10},"f2":{"seq":0,"stock":10}}
stock-=2;log.append({"seq":1,"stock":stock})
def apply(name):
 r=replicas[name]
 for e in log[r["seq"]:]:r.update(seq=e["seq"],stock=e["stock"])
apply("f1")
print("Leader:",stock,"f1:",replicas["f1"]["stock"],"stale f2:",replicas["f2"]["stock"])
print("Lag:",{k:len(log)-v["seq"] for k,v in replicas.items()})
apply("f2");print("After catch-up:",replicas)
