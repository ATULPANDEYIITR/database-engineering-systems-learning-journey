#!/usr/bin/env python3
"""Day 111: Wide-Column Databases. Design partition keys and clustering columns for bounded, predictable access to device histories."""
from __future__ import annotations

from collections import defaultdict
rows=[("sensor-1","10:00",21.4),("sensor-1","10:05",21.8),("sensor-1","10:10",22.1),("sensor-2","10:00",19.2)]
parts=defaultdict(list)
for device,t,v in rows:parts[device].append((t,v))
for values in parts.values():values.sort()
print("sensor-1 time range:",[(t,v) for t,v in parts["sensor-1"] if "10:03"<=t<="10:10"])
print("Partition sizes:",{k:len(v) for k,v in parts.items()})
print("Query design rule: include the partition key and bound the clustering range.")
