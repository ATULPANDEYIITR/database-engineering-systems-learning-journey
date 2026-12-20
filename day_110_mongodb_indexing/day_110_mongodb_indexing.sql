-- Day 110: MongoDB Indexing
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day110;
SET search_path TO lesson_day110,public;
CREATE TABLE IF NOT EXISTS products(id BIGINT PRIMARY KEY,category TEXT NOT NULL,price NUMERIC(12,2) NOT NULL);
INSERT INTO products SELECT n,(ARRAY['laptop','phone','chair'])[((n-1)%3)+1],10000+((n*137)%90000) FROM generate_series(1,30000)n ON CONFLICT DO NOTHING;
CREATE INDEX IF NOT EXISTS idx_products_category ON products(category);
CREATE INDEX IF NOT EXISTS idx_products_category_price ON products(category,price);
ANALYZE products;
EXPLAIN (ANALYZE,BUFFERS) SELECT id,price FROM products WHERE category='laptop' AND price BETWEEN 20000 AND 50000 ORDER BY price;
SELECT indexrelname,idx_scan,idx_tup_read FROM pg_stat_user_indexes WHERE indexrelname LIKE 'idx_products%';
