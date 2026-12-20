#!/usr/bin/env node
"use strict";
/* Day 113: Time-Series Databases. Aggregate timestamped measurements into windows and apply retention based on event time. */
"use strict";
const rows=[["pump-1","2026-12-20T10:00:05Z",41.2],["pump-1","2026-12-20T10:00:25Z",42],["pump-1","2026-12-20T10:01:10Z",43.1],["pump-2","2026-12-20T10:00:15Z",38.4]],b=new Map();
for(const [d,t,v] of rows){const m=Math.floor(Date.parse(t)/60000)*60000,k=d+"|"+m;if(!b.has(k))b.set(k,[]);b.get(k).push(v);}
for(const [k,v] of b){const s=v.reduce((a,x)=>a+x,0);console.log(k,{count:v.length,avg:s/v.length,min:Math.min(...v),max:Math.max(...v)});}
console.log("retained after cutoff:",rows.filter(r=>Date.parse(r[1])>=Date.parse("2026-12-20T10:01:00Z")).length);
