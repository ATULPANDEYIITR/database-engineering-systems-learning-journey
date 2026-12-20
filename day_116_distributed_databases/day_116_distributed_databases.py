#!/usr/bin/env python3
"""Day 116: Distributed Databases. Model coordinator routing, single-shard reads, scatter-gather aggregates and explicit incomplete results."""
from __future__ import annotations

shards={"north":[("N1","C1",1200),("N2","C2",800)],"south":[("S1","C3",1500)],"west":[("W1","C1",700)]}
route={"C1":"north","C2":"north","C3":"south"}
def scatter(available):
 partial={k:sum(r[2] for r in v) for k,v in shards.items() if k in available}
 missing=set(shards)-available
 return {"complete":not missing,"total":sum(partial.values()),"partial":partial,"missing":sorted(missing)}
print("Point lookup owner:",route["C1"])
print("Complete report:",scatter(set(shards)))
print("Degraded report:",scatter({"north","south"}))
