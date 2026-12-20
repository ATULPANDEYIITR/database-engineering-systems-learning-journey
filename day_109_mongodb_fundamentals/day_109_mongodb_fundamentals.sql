-- Day 109: MongoDB Fundamentals
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day109;
SET search_path TO lesson_day109,public;
CREATE TABLE IF NOT EXISTS tickets(id TEXT PRIMARY KEY,document JSONB NOT NULL);
INSERT INTO tickets VALUES('T1','{"customer":"Asha","status":"open","priority":5}'),('T2','{"customer":"Ravi","status":"open","priority":2}'),('T3','{"customer":"Mina","status":"resolved","priority":4}') ON CONFLICT DO NOTHING;
SELECT id,document->>'customer' AS customer FROM tickets WHERE document->>'status'='open' AND (document->>'priority')::int>=4;
UPDATE tickets SET document=document||'{"status":"in_progress"}'::jsonb WHERE id='T1';
DELETE FROM tickets WHERE id='T3';
SELECT * FROM tickets;
