-- Day 114: NoSQL Data Modeling
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day114;
SET search_path TO lesson_day114,public;
CREATE TABLE IF NOT EXISTS products(sku TEXT PRIMARY KEY,name TEXT,current_price NUMERIC(12,2));
CREATE TABLE IF NOT EXISTS orders(order_id TEXT PRIMARY KEY,customer_id TEXT);
CREATE TABLE IF NOT EXISTS order_lines(order_id TEXT REFERENCES orders,sku TEXT REFERENCES products,line_no INT,snapshot JSONB,qty INT CHECK(qty>0),PRIMARY KEY(order_id,line_no));
INSERT INTO products VALUES('SKU-1','Keyboard',2500) ON CONFLICT DO NOTHING;
INSERT INTO orders VALUES('O1','C1') ON CONFLICT DO NOTHING;
INSERT INTO order_lines VALUES('O1','SKU-1',1,'{"name":"Keyboard","purchase_price":2300}',2) ON CONFLICT DO NOTHING;
SELECT snapshot->>'name',(snapshot->>'purchase_price')::numeric AS purchase_price,qty FROM order_lines WHERE order_id='O1';
UPDATE products SET current_price=2700 WHERE sku='SKU-1';
SELECT current_price FROM products WHERE sku='SKU-1';
