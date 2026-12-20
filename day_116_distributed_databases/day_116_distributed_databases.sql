-- Day 116: Distributed Databases
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day116;
SET search_path TO lesson_day116,public;
CREATE TABLE IF NOT EXISTS shard_catalog(shard_name TEXT PRIMARY KEY,is_available BOOLEAN NOT NULL);
CREATE TABLE IF NOT EXISTS orders(shard_name TEXT REFERENCES shard_catalog,order_id TEXT,customer_id TEXT,amount NUMERIC(12,2),PRIMARY KEY(shard_name,order_id));
INSERT INTO shard_catalog VALUES('north',true),('south',true),('west',true) ON CONFLICT DO NOTHING;
INSERT INTO orders VALUES('north','N1','C1',1200),('north','N2','C2',800),('south','S1','C3',1500),('west','W1','C1',700) ON CONFLICT DO NOTHING;
SELECT * FROM orders WHERE shard_name='north' AND customer_id='C1';
SELECT shard_name,sum(amount) AS partial_total FROM orders GROUP BY shard_name;
UPDATE shard_catalog SET is_available=false WHERE shard_name='west';
SELECT bool_and(is_available) AS global_result_complete FROM shard_catalog;
