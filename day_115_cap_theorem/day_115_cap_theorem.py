#!/usr/bin/env python3
"""Day 115: CAP Theorem. Calculate majority quorum and compare quorum-based consistency with local availability during a network partition."""
from __future__ import annotations

nodes={"A":True,"B":True,"C":False};quorum=len(nodes)//2+1
def write(ids,value):
 acks=sum(nodes[n] for n in ids)
 return {"accepted":acks>=quorum,"acks":acks,"value":value if acks>=quorum else None}
print("Majority-side CP write:",write(["A","B"],120))
print("Isolated CP write:",write(["C"],125))
print("AP local values may diverge:",{"A":120,"B":120,"C":125})
print("After healing, an explicit reconciliation policy is required.")
