#!/usr/bin/env python3
"""Day 113: Time-Series Databases. Aggregate timestamped measurements into windows and apply retention based on event time."""
from __future__ import annotations

from collections import defaultdict
from datetime import datetime,timezone
rows=[("pump-1","2026-12-20T10:00:05+00:00",41.2),("pump-1","2026-12-20T10:00:25+00:00",42.0),("pump-1","2026-12-20T10:01:10+00:00",43.1),("pump-2","2026-12-20T10:00:15+00:00",38.4)]
b=defaultdict(list)
for device,iso,value in rows:
 t=datetime.fromisoformat(iso).astimezone(timezone.utc);key=(device,t.replace(second=0,microsecond=0));b[key].append(value)
for (device,minute),v in sorted(b.items()):print(device,minute.isoformat(),"count",len(v),"avg",round(sum(v)/len(v),2),"min",min(v),"max",max(v))
cut=datetime(2026,12,20,10,1,tzinfo=timezone.utc);print("retained",sum(datetime.fromisoformat(r[1])>=cut for r in rows))
