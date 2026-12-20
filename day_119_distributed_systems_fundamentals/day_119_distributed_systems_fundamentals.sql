-- Day 119: Distributed Systems Fundamentals
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day119;
SET search_path TO lesson_day119,public;
CREATE TABLE IF NOT EXISTS coordination_nodes(node_id TEXT PRIMARY KEY,term BIGINT,voted_for TEXT,logical_clock BIGINT);
CREATE TABLE IF NOT EXISTS coordination_log(log_index BIGINT PRIMARY KEY,term BIGINT,command JSONB,acks INT,committed BOOLEAN);
INSERT INTO coordination_nodes VALUES('A',7,'A',3),('B',7,'A',2),('C',7,NULL,1) ON CONFLICT DO NOTHING;
SELECT count(*) AS nodes,(count(*)/2)+1 AS majority_quorum FROM coordination_nodes;
SELECT voted_for,count(*) AS votes FROM coordination_nodes WHERE term=7 AND voted_for IS NOT NULL GROUP BY voted_for;
INSERT INTO coordination_log VALUES(1,7,'{"set_config":"v2"}',2,true) ON CONFLICT DO NOTHING;
SELECT * FROM coordination_log;
