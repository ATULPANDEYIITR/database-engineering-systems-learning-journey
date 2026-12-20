#!/usr/bin/env python3
"""Day 108: Document Databases. Model flexible JSON-like documents, validate shared fields, query nested attributes and perform safe partial updates."""
from __future__ import annotations

from copy import deepcopy
docs={"P1":{"_id":"P1","name":"Laptop","attributes":{"ram_gb":16,"storage_gb":512},"version":1},
"P2":{"_id":"P2","name":"Phone","attributes":{"camera_mp":50,"battery_mah":5000},"version":1}}
def get_path(d,path):
 for part in path.split("."):
  if not isinstance(d,dict) or part not in d:return None
  d=d[part]
 return d
def set_path(d,path,value):
 parts=path.split(".");cur=d
 for p in parts[:-1]:cur=cur.setdefault(p,{})
 cur[parts[-1]]=value
for d in docs.values():
 if not d.get("_id") or not isinstance(d.get("attributes"),dict):raise ValueError("invalid document")
print("Nested RAM query:",[k for k,d in docs.items() if get_path(d,"attributes.ram_gb")==16])
updated=deepcopy(docs["P1"]);set_path(updated,"attributes.ram_gb",32);updated["version"]=2;docs["P1"]=updated
print("Partial update preserves storage:",docs["P1"]["attributes"])
