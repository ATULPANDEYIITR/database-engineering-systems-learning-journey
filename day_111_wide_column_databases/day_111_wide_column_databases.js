#!/usr/bin/env node
"use strict";
/* Day 111: Wide-Column Databases. Design partition keys and clustering columns for bounded, predictable access to device histories. */
"use strict";
const rows=[["sensor-1","10:00",21.4],["sensor-1","10:05",21.8],["sensor-1","10:10",22.1],["sensor-2","10:00",19.2]],parts=new Map();
for(const [d,t,v] of rows){if(!parts.has(d))parts.set(d,[]);parts.get(d).push({t,v});}
for(const v of parts.values())v.sort((a,b)=>a.t.localeCompare(b.t));
console.log("sensor-1 range:",parts.get("sensor-1").filter(r=>r.t>="10:03"&&r.t<="10:10"));
console.log("Partition sizes:",Object.fromEntries([...parts].map(([k,v])=>[k,v.length])));
