#!/usr/bin/env node
"use strict";
/* Day 118: Sharding. Route tenants deterministically, compare key distribution and understand hot keys and rebalancing. */
"use strict";const crypto=require("node:crypto");
function shard(key,n=4){const h=crypto.createHash("sha256").update(key).digest().readBigUInt64BE(0);return Number(h%BigInt(n));}
const counts=[0,0,0,0];for(let i=0;i<1000;i++)counts[shard("tenant-"+String(i).padStart(4,"0"))]++;
console.log("Distribution:",counts,"enterprise route:",shard("tenant-enterprise"));
