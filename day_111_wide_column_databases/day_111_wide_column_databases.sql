-- Day 111: Wide-Column Databases
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day111;
SET search_path TO lesson_day111,public;
CREATE TABLE IF NOT EXISTS sensor_readings(device_id TEXT NOT NULL,observed_at TIMESTAMPTZ NOT NULL,value NUMERIC(8,2) NOT NULL,PRIMARY KEY(device_id,observed_at));
INSERT INTO sensor_readings VALUES('sensor-1','2026-12-20 10:00+00',21.4),('sensor-1','2026-12-20 10:05+00',21.8),('sensor-1','2026-12-20 10:10+00',22.1),('sensor-2','2026-12-20 10:00+00',19.2) ON CONFLICT DO NOTHING;
SELECT * FROM sensor_readings WHERE device_id='sensor-1' AND observed_at BETWEEN '2026-12-20 10:03+00' AND '2026-12-20 10:10+00' ORDER BY observed_at;
SELECT device_id,count(*) AS partition_rows FROM sensor_readings GROUP BY device_id;
