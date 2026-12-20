#!/usr/bin/env node
"use strict";
/* Day 115: CAP Theorem. Calculate majority quorum and compare quorum-based consistency with local availability during a network partition. */
"use strict";
const reach={A:true,B:true,C:false},quorum=2;
function write(ids,value){const acks=ids.filter(x=>reach[x]).length;return {accepted:acks>=quorum,acks,value:acks>=quorum?value:null};}
console.log("Majority CP:",write(["A","B"],120),"isolated CP:",write(["C"],125));
console.log("AP local values:",{A:120,B:120,C:125},"require reconciliation after healing.");
