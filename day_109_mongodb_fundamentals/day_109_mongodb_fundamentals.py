#!/usr/bin/env python3
"""Day 109: MongoDB Fundamentals. Implement collection CRUD, unique document identifiers, compound query predicates and field projections."""
from __future__ import annotations

class Collection:
 def __init__(self):self.docs={}
 def insert_one(self,d):
  if not d.get("_id") or d["_id"] in self.docs:raise ValueError("missing or duplicate _id")
  self.docs[d["_id"]]=dict(d);return d["_id"]
 def find(self,test,fields=None):
  rows=[d.copy() for d in self.docs.values() if test(d)]
  return rows if fields is None else [{k:d[k] for k in fields if k in d} for d in rows]
 def update_one(self,key,changes):
  if key not in self.docs:return 0
  self.docs[key].update(changes);return 1
 def delete_one(self,key):return int(self.docs.pop(key,None) is not None)
c=Collection()
for d in [{"_id":"T1","customer":"Asha","status":"open","priority":5},{"_id":"T2","customer":"Ravi","status":"open","priority":2},{"_id":"T3","customer":"Mina","status":"resolved","priority":4}]:c.insert_one(d)
print("Find:",c.find(lambda d:d["status"]=="open" and d["priority"]>=4,["_id","customer","priority"]))
print("Update count:",c.update_one("T1",{"status":"in_progress"}),"delete count:",c.delete_one("T3"))
