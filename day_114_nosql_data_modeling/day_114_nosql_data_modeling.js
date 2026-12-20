#!/usr/bin/env node
"use strict";
/* Day 114: NoSQL Data Modeling. Choose embedded and referenced data from access patterns, growth limits and historical consistency requirements. */
"use strict";
const catalogue=new Map([["SKU-1",{name:"Keyboard",price:2500}]]),order={id:"O1",items:[{sku:"SKU-1",nameSnapshot:"Keyboard",purchasePrice:2300,qty:2}]};
console.log("Historical total:",order.items.reduce((s,x)=>s+x.purchasePrice*x.qty,0));
catalogue.get("SKU-1").price=2700;console.log("Current:",catalogue.get("SKU-1").price,"historical:",order.items[0].purchasePrice);
