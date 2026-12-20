#!/usr/bin/env node
"use strict";
/* Day 117: Replication. Trace a leader write through a log, measure follower lag and demonstrate stale reads and catch-up. */
"use strict";
const log=[{seq:1,stock:8}],r={f1:{seq:1,stock:8},f2:{seq:0,stock:10}};
console.log("Leader=8 f1=",r.f1.stock,"stale f2=",r.f2.stock);
console.log("lag:",Object.fromEntries(Object.entries(r).map(([k,v])=>[k,log.length-v.seq])));
r.f2={seq:1,stock:log[0].stock};console.log("After catch-up:",r);
