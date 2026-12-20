-- Day 108: Document Databases
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day108;
SET search_path TO lesson_day108,public;
CREATE TABLE IF NOT EXISTS products(document_id TEXT PRIMARY KEY,body JSONB NOT NULL CHECK(jsonb_typeof(body)='object'),version INT NOT NULL DEFAULT 1);
INSERT INTO products VALUES('P1','{"name":"Laptop","attributes":{"ram_gb":16,"storage_gb":512}}',1),('P2','{"name":"Phone","attributes":{"camera_mp":50,"battery_mah":5000}}',1) ON CONFLICT DO NOTHING;
CREATE INDEX IF NOT EXISTS idx_products_attributes ON products USING GIN((body->'attributes'));
SELECT document_id FROM products WHERE body#>>'{attributes,ram_gb}'='16';
UPDATE products SET body=jsonb_set(body,'{attributes,ram_gb}','32'::jsonb),version=version+1 WHERE document_id='P1';
SELECT * FROM products;
