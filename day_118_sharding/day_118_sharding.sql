-- Day 118: Sharding
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day118;
SET search_path TO lesson_day118,public;
CREATE TABLE IF NOT EXISTS tenant_shard_map(tenant_id TEXT PRIMARY KEY,shard_id SMALLINT CHECK(shard_id BETWEEN 0 AND 3),map_version INT NOT NULL DEFAULT 1);
INSERT INTO tenant_shard_map(tenant_id,shard_id) SELECT 'tenant-'||lpad(n::text,4,'0'),mod((hashtextextended('tenant-'||lpad(n::text,4,'0'),0)::bigint & 2147483647),4)::smallint FROM generate_series(0,999)n ON CONFLICT DO NOTHING;
SELECT shard_id,count(*) AS tenants FROM tenant_shard_map GROUP BY shard_id ORDER BY shard_id;
SELECT * FROM tenant_shard_map WHERE tenant_id='tenant-0500';
