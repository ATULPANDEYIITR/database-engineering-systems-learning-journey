#!/usr/bin/env python3
"""Day 112: Graph Databases. Represent relationships as nodes and edges, then traverse an unweighted graph using breadth-first search."""
from __future__ import annotations

from collections import defaultdict,deque
edges=[("C1","D1","USED_DEVICE"),("C2","D1","USED_DEVICE"),("C2","A1","OWNS"),("C3","A1","OWNS")]
g=defaultdict(list)
for a,b,label in edges:g[a].append((b,label));g[b].append((a,label))
def bfs(start,end):
 q=deque([(start,[start])]);seen={start}
 while q:
  node,path=q.popleft()
  if node==end:return path
  for nxt,_ in g[node]:
   if nxt not in seen:seen.add(nxt);q.append((nxt,path+[nxt]))
 return None
print("Direct relationships:",g["C1"]);print("Shortest path:",bfs("C1","C3"))
