#!/usr/bin/env node
"use strict";
/* Day 109: MongoDB Fundamentals. Implement collection CRUD, unique document identifiers, compound query predicates and field projections. */
"use strict";
class Collection{constructor(){this.docs=new Map();}
 insertOne(d){if(!d._id||this.docs.has(d._id))throw Error("missing or duplicate _id");this.docs.set(d._id,{...d});}
 find(test,fields){return [...this.docs.values()].filter(test).map(d=>fields?Object.fromEntries(fields.filter(k=>k in d).map(k=>[k,d[k]])):{...d});}
 updateOne(id,changes){if(!this.docs.has(id))return 0;this.docs.set(id,{...this.docs.get(id),...changes});return 1;}
 deleteOne(id){return Number(this.docs.delete(id));}}
const c=new Collection();[{_id:"T1",customer:"Asha",status:"open",priority:5},{_id:"T2",customer:"Ravi",status:"open",priority:2},{_id:"T3",customer:"Mina",status:"resolved",priority:4}].forEach(d=>c.insertOne(d));
console.log("Find:",c.find(d=>d.status==="open"&&d.priority>=4,["_id","customer","priority"]));
console.log("Update:",c.updateOne("T1",{status:"in_progress"}),"delete:",c.deleteOne("T3"));
