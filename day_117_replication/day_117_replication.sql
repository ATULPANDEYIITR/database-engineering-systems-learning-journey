-- Day 117: Replication
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day117;
SET search_path TO lesson_day117,public;
CREATE TABLE IF NOT EXISTS replication_log(seq BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,entity_key TEXT,new_value JSONB);
CREATE TABLE IF NOT EXISTS replica_positions(replica TEXT PRIMARY KEY,applied_seq BIGINT NOT NULL DEFAULT 0);
INSERT INTO replica_positions VALUES('f1',1),('f2',0) ON CONFLICT DO NOTHING;
INSERT INTO replication_log(entity_key,new_value) VALUES('inventory:SKU1','{"stock":8}') ON CONFLICT DO NOTHING;
SELECT replica,coalesce((SELECT max(seq) FROM replication_log),0)-applied_seq AS lag_events FROM replica_positions;
UPDATE replica_positions SET applied_seq=(SELECT max(seq) FROM replication_log) WHERE replica='f2';
SELECT * FROM replica_positions;
