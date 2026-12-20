#!/usr/bin/env python3
"""Day 114: NoSQL Data Modeling. Choose embedded and referenced data from access patterns, growth limits and historical consistency requirements."""
from __future__ import annotations

catalogue={"SKU-1":{"name":"Keyboard","price":2500}}
order={"id":"O1","items":[{"sku":"SKU-1","name_snapshot":"Keyboard","purchase_price":2300,"qty":2}]}
print("Historical total:",sum(x["purchase_price"]*x["qty"] for x in order["items"]))
catalogue["SKU-1"]["price"]=2700
print("Current catalogue:",catalogue["SKU-1"]["price"],"historical order:",order["items"][0]["purchase_price"])
print("Embed bounded immutable purchase facts; reference the live product by SKU.")
