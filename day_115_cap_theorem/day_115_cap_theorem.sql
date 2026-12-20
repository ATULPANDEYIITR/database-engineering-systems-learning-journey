-- Day 115: CAP Theorem
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day115;
SET search_path TO lesson_day115,public;
CREATE TABLE IF NOT EXISTS replica_status(node_id TEXT PRIMARY KEY,reachable BOOLEAN NOT NULL);
INSERT INTO replica_status VALUES('A',true),('B',true),('C',false) ON CONFLICT(node_id) DO UPDATE SET reachable=EXCLUDED.reachable;
SELECT count(*) AS replicas,(count(*)/2)+1 AS quorum,count(*) FILTER(WHERE reachable) AS reachable,
 count(*) FILTER(WHERE reachable)>=(count(*)/2)+1 AS quorum_write_allowed FROM replica_status;
CREATE TABLE IF NOT EXISTS local_values(node_id TEXT PRIMARY KEY,value INT);
INSERT INTO local_values VALUES('A',120),('B',120),('C',125) ON CONFLICT(node_id) DO UPDATE SET value=EXCLUDED.value;
SELECT * FROM local_values ORDER BY node_id;
