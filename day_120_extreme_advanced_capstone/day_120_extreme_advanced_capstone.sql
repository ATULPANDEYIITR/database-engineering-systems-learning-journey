-- Day 120: Extreme Advanced Capstone
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day120;
SET search_path TO lesson_day120,public;
CREATE TABLE IF NOT EXISTS capstone_shards(shard_id SMALLINT PRIMARY KEY,region TEXT,map_version INT);
CREATE TABLE IF NOT EXISTS capstone_tenants(tenant_id TEXT PRIMARY KEY,shard_id SMALLINT REFERENCES capstone_shards,route_version INT);
CREATE TABLE IF NOT EXISTS capstone_replicas(shard_id SMALLINT REFERENCES capstone_shards,replica_id TEXT,role TEXT,available BOOLEAN,applied_seq BIGINT DEFAULT 0,PRIMARY KEY(shard_id,replica_id));
CREATE TABLE IF NOT EXISTS capstone_orders(shard_id SMALLINT,order_id TEXT,tenant_id TEXT REFERENCES capstone_tenants,amount NUMERIC(12,2) CHECK(amount>=0),seq BIGINT,PRIMARY KEY(shard_id,order_id));
CREATE TABLE IF NOT EXISTS capstone_idempotency(tenant_id TEXT,idempotency_key TEXT,response JSONB,PRIMARY KEY(tenant_id,idempotency_key));
CREATE TABLE IF NOT EXISTS capstone_metrics(at TIMESTAMPTZ DEFAULT now(),operation TEXT,latency_ms NUMERIC,outcome TEXT);
INSERT INTO capstone_shards VALUES(0,'ap-south-1',1),(1,'eu-west-1',1),(2,'us-east-1',1) ON CONFLICT DO NOTHING;
INSERT INTO capstone_tenants VALUES('tenant-42',0,1) ON CONFLICT DO NOTHING;
INSERT INTO capstone_replicas VALUES(0,'node-a','leader',true,1),(0,'node-b','follower',true,1),(0,'node-c','follower',true,1) ON CONFLICT DO NOTHING;
SELECT shard_id,count(*) FILTER(WHERE available) AS available,count(*) AS configured,count(*) FILTER(WHERE available)>=(count(*)/2)+1 AS quorum_ready FROM capstone_replicas GROUP BY shard_id;
SELECT shard_id,replica_id,max(applied_seq) OVER(PARTITION BY shard_id)-applied_seq AS lag FROM capstone_replicas;
