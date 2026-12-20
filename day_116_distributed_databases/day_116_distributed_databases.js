#!/usr/bin/env node
"use strict";
/* Day 116: Distributed Databases. Model coordinator routing, single-shard reads, scatter-gather aggregates and explicit incomplete results. */
"use strict";
const shards={north:[["N1","C1",1200],["N2","C2",800]],south:[["S1","C3",1500]],west:[["W1","C1",700]]};
function scatter(up){const partial={},missing=[];for(const [k,v] of Object.entries(shards)){if(!up.has(k)){missing.push(k);continue;}partial[k]=v.reduce((s,r)=>s+r[2],0);}return {complete:!missing.length,total:Object.values(partial).reduce((a,b)=>a+b,0),partial,missing};}
console.log("C1 routed to north");console.log("Complete:",scatter(new Set(Object.keys(shards))));console.log("Degraded:",scatter(new Set(["north","south"])));
