#!/usr/bin/env python3
"""Day 119: Distributed Systems Fundamentals. Use quorum, logical clocks and replicated-log acknowledgements to reason about coordination and partial failures."""
from __future__ import annotations

class Clock:
 def __init__(self):self.v=0
 def local(self):self.v+=1;return self.v
 def receive(self,r):self.v=max(self.v,r)+1;return self.v
a,b=Clock(),Clock();a1=a.local();b1=b.local();a2=a.receive(b1)
quorum=3//2+1;votes={"A":"A","B":"A","C":None}
count=sum(v=="A" for v in votes.values());acks={"A","B"}
print("Lamport:",a1,b1,a2,"elected:",count>=quorum,"log committed:",len(acks)>=quorum)
