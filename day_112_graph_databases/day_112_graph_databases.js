#!/usr/bin/env node
"use strict";
/* Day 112: Graph Databases. Represent relationships as nodes and edges, then traverse an unweighted graph using breadth-first search. */
"use strict";
const edges=[["C1","D1"],["C2","D1"],["C2","A1"],["C3","A1"]],g=new Map();
for(const [a,b] of edges){for(const n of [a,b])if(!g.has(n))g.set(n,[]);g.get(a).push(b);g.get(b).push(a);}
function bfs(s,e){const q=[[s,[s]]],seen=new Set([s]);while(q.length){const [n,p]=q.shift();if(n===e)return p;for(const x of g.get(n)||[])if(!seen.has(x)){seen.add(x);q.push([x,[...p,x]]);}}return null;}
console.log("Direct relationships:",g.get("C1"));console.log("Shortest path:",bfs("C1","C3"));
