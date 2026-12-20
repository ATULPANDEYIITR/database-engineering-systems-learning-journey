-- Day 112: Graph Databases
-- PostgreSQL learning script; run in a disposable database.
CREATE SCHEMA IF NOT EXISTS lesson_day112;
SET search_path TO lesson_day112,public;
CREATE TABLE IF NOT EXISTS graph_nodes(node_id TEXT PRIMARY KEY,label TEXT NOT NULL,properties JSONB NOT NULL DEFAULT '{}'::jsonb);
CREATE TABLE IF NOT EXISTS graph_edges(source_id TEXT REFERENCES graph_nodes,target_id TEXT REFERENCES graph_nodes,relationship TEXT NOT NULL,PRIMARY KEY(source_id,target_id,relationship));
INSERT INTO graph_nodes VALUES('C1','Customer','{}'),('C2','Customer','{}'),('C3','Customer','{}'),('D1','Device','{}'),('A1','Account','{}') ON CONFLICT DO NOTHING;
INSERT INTO graph_edges VALUES('C1','D1','USED_DEVICE'),('C2','D1','USED_DEVICE'),('C2','A1','OWNS'),('C3','A1','OWNS') ON CONFLICT DO NOTHING;
WITH RECURSIVE w(node,path,depth) AS (SELECT 'C1'::text,ARRAY['C1'::text],0 UNION ALL
 SELECT CASE WHEN e.source_id=w.node THEN e.target_id ELSE e.source_id END,
 w.path||CASE WHEN e.source_id=w.node THEN e.target_id ELSE e.source_id END,w.depth+1
 FROM w JOIN graph_edges e ON e.source_id=w.node OR e.target_id=w.node
 WHERE (CASE WHEN e.source_id=w.node THEN e.target_id ELSE e.source_id END)<>ALL(w.path) AND w.depth<5)
SELECT path,depth FROM w WHERE node='C3' ORDER BY depth LIMIT 1;
