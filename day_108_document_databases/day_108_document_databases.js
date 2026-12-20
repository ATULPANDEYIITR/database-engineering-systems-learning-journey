#!/usr/bin/env node
"use strict";
/* Day 108: Document Databases. Model flexible JSON-like documents, validate shared fields, query nested attributes and perform safe partial updates. */
"use strict";
const docs=new Map([["P1",{_id:"P1",name:"Laptop",attributes:{ram_gb:16,storage_gb:512},version:1}],
["P2",{_id:"P2",name:"Phone",attributes:{camera_mp:50,battery_mah:5000},version:1}]]);
const getPath=(d,p)=>p.split(".").reduce((v,k)=>v?.[k],d);
for(const d of docs.values())if(!d._id||!d.attributes||typeof d.attributes!=="object")throw Error("invalid document");
console.log("Nested RAM query:",[...docs].filter(([k,d])=>getPath(d,"attributes.ram_gb")===16).map(([k])=>k));
const u=structuredClone(docs.get("P1"));u.attributes.ram_gb=32;u.version++;docs.set("P1",u);
console.log("Partial update:",docs.get("P1").attributes);
