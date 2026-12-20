-- Day 113: Time-Series Databases
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day113;
SET search_path TO lesson_day113,public;
CREATE TABLE IF NOT EXISTS measurements(device_id TEXT,event_time TIMESTAMPTZ,value NUMERIC(10,3),PRIMARY KEY(device_id,event_time));
CREATE INDEX IF NOT EXISTS idx_measurements_time_brin ON measurements USING BRIN(event_time);
INSERT INTO measurements VALUES('pump-1','2026-12-20 10:00:05+00',41.2),('pump-1','2026-12-20 10:00:25+00',42),('pump-1','2026-12-20 10:01:10+00',43.1),('pump-2','2026-12-20 10:00:15+00',38.4) ON CONFLICT DO NOTHING;
SELECT device_id,date_trunc('minute',event_time) AS bucket,count(*),round(avg(value),2),min(value),max(value) FROM measurements GROUP BY device_id,date_trunc('minute',event_time) ORDER BY 1,2;
SELECT count(*) AS older_than_retention FROM measurements WHERE event_time<'2026-12-20 10:01+00';
