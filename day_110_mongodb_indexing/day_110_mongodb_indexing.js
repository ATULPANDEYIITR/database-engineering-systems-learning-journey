#!/usr/bin/env node
"use strict";
/* Day 110: MongoDB Indexing. Compare collection scans with secondary and compound indexes; interpret selectivity and index maintenance costs. */
"use strict";
const {performance}=require("node:perf_hooks");const rows=Array.from({length:30000},(_,i)=>({id:i,category:["laptop","phone","chair"][i%3],price:10000+(i*137)%90000}));
const idx=new Map();for(const r of rows){if(!idx.has(r.category))idx.set(r.category,[]);idx.get(r.category).push(r.id);}
for(const c of ["laptop","phone","chair"]){let t=performance.now();const scan=rows.filter(r=>r.category===c);const a=performance.now()-t;t=performance.now();const hits=idx.get(c);const b=performance.now()-t;if(scan.length!==hits.length)throw Error("index mismatch");console.log(c,hits.length,"scan_ms",a.toFixed(3),"index_ms",b.toFixed(3));}
console.log("Compound range:",rows.filter(r=>r.category==="laptop"&&r.price>=20000&&r.price<=50000).length);
