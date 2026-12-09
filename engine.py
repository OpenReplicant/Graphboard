"""The graph as operations, for a caller that writes and counts at run time, such as the harness's engine:

    upsert_node, get_node, upsert_edge, count, neighbours, ancestors, put (a vector), nearest, export, load

Postgres (with pgvector) is the engine; Files is the reference, in memory, and says what each operation means. JSON
lines are the interchange, rows as `graphboard.py export` writes them, plus embeddings/<model>.jsonl {id, vector}.
Boards stay the checked, cited originals: nothing here writes to one. Vectors are the caller's, under the name of the
model that made them; embed() asks a server on this computer. There is no query operation yet: SPARQL is over boards."""

import json
import math
from pathlib import Path

import recall


def embed(url, model, texts):
    """Vectors for TEXTS from an OpenAI-style embeddings server on this computer."""
    import urllib.parse
    if urllib.parse.urlsplit(url).hostname not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("the embeddings server must be on this computer")
    return recall.embed(url.rstrip("/"), model, list(texts))


class Engine:
    def export(self, folder):
        out = Path(folder)
        out.mkdir(parents=True, exist_ok=True)
        nodes, edges, vectors = self.rows()
        write = lambda path, rows: path.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
        write(out / "nodes.jsonl", nodes)
        write(out / "edges.jsonl", edges)
        for model, found in vectors.items():
            (out / "embeddings").mkdir(exist_ok=True)
            write(out / "embeddings" / (model.replace("/", "__") + ".jsonl"), found)

    def load(self, folder):
        """Upsert what an export (the engine's or a board's) holds."""
        folder = Path(folder)
        read = lambda p: [json.loads(l) for l in p.read_text().splitlines() if l.strip()] if p.is_file() else []
        for n in read(folder / "nodes.jsonl"):
            self.upsert_node(n.pop("id"), n)
        for e in read(folder / "edges.jsonl"):
            self.upsert_edge(e["source"], e["relation"], e["target"], e.get("fields"))
        for path in sorted((folder / "embeddings").glob("*.jsonl")):
            for row in read(path):
                self.put(row["id"], path.stem.replace("__", "/"), row["vector"])


class Files(Engine):
    def __init__(self):
        self.nodes, self.edges, self.vectors = {}, {}, {}

    def upsert_node(self, id, data):
        self.nodes[id] = {**self.nodes.get(id, {}), **data}

    def get_node(self, id):
        """The node's data, or None."""
        return self.nodes.get(id)

    def upsert_edge(self, source, relation, target, fields=None):
        key = source, relation, target
        self.edges[key] = {**self.edges.get(key, {}), **(fields or {})}

    def ancestors(self, id, relation, limit=32):
        """[(id, depth)] reached by following RELATION edges from ID, nearest first (a situation's parents, then theirs).
        Each id once, at its shortest depth; stops at LIMIT levels, so a cycle ends."""
        seen, found, level = {id}, [], [id]
        for depth in range(1, limit + 1):
            level = sorted({e["target"] for i in level for e in self.neighbours(i, relation)} - seen)
            if not level:
                break
            seen.update(level)
            found += [(i, depth) for i in level]
        return found

    def count(self, source, relation, target, name, by=1):
        """Add BY to a number on an edge, making both if new. Returns the number now."""
        held = self.edges.setdefault((source, relation, target), {})
        held[name] = held.get(name, 0) + by
        return held[name]

    def neighbours(self, id, relation=None, back=False):
        end = 2 if back else 0
        return [{"source": s, "relation": r, "target": t, "fields": f} for (s, r, t), f in sorted(self.edges.items())
                if (s, r, t)[end] == id and relation in (None, r)]

    def put(self, id, model, vector):
        self.vectors.setdefault(model, {})[id] = [float(x) for x in vector]

    def nearest(self, model, vector, k=5):
        """[(id, cosine)], closest first."""
        def cosine(a, b):
            size = math.hypot(*a) * math.hypot(*b)
            return sum(x * y for x, y in zip(a, b, strict=True)) / size if size else 0.0
        found = [(i, cosine(vector, v)) for i, v in self.vectors.get(model, {}).items()]
        return sorted(found, key=lambda x: (-x[1], x[0]))[:k]

    def rows(self):
        return ([{"id": i, **d} for i, d in sorted(self.nodes.items())],
                [{"source": s, "relation": r, "target": t, **({"fields": f} if f else {})}
                 for (s, r, t), f in sorted(self.edges.items())],
                {m: [{"id": i, "vector": v} for i, v in sorted(found.items())] for m, found in self.vectors.items()})


SCHEMA = """
CREATE EXTENSION IF NOT EXISTS vector;
CREATE TABLE IF NOT EXISTS gb_node (graph text, id text, data jsonb NOT NULL, PRIMARY KEY (graph, id));
CREATE TABLE IF NOT EXISTS gb_edge (graph text, source text, relation text, target text, fields jsonb NOT NULL,
    PRIMARY KEY (graph, source, relation, target));
CREATE INDEX IF NOT EXISTS gb_edge_back ON gb_edge (graph, target, relation);
CREATE TABLE IF NOT EXISTS gb_vector (graph text, model text, id text, vector vector NOT NULL, PRIMARY KEY (graph, model, id));
"""


class Postgres(Engine):
    """One named graph in a Postgres database. nearest is an exact scan: an index needs a fixed size per model, and
    none is made until one is measured to be needed."""

    def __init__(self, url, graph):
        import psycopg
        from psycopg.types.json import Jsonb
        self.db, self.graph, self.json = psycopg.connect(url, autocommit=True), graph, Jsonb
        with self.db.transaction():
            self.db.execute("SELECT pg_advisory_xact_lock(727274)")     # two starting at once make the tables once
            self.db.execute(SCHEMA)

    def upsert_node(self, id, data):
        self.db.execute("INSERT INTO gb_node VALUES (%s, %s, %s) ON CONFLICT (graph, id) DO UPDATE SET data = gb_node.data || excluded.data",
                        (self.graph, id, self.json(data)))

    def get_node(self, id):
        found = self.db.execute("SELECT data FROM gb_node WHERE graph = %s AND id = %s", (self.graph, id)).fetchone()
        return found[0] if found else None

    def ancestors(self, id, relation, limit=32):
        return [(i, d) for i, d in self.db.execute(
            "WITH RECURSIVE up(id, depth) AS (SELECT %(i)s::text, 0 UNION "
            "SELECT e.target, up.depth + 1 FROM up JOIN gb_edge e ON e.graph = %(g)s AND e.source = up.id AND e.relation = %(r)s "
            "WHERE up.depth < %(l)s) SELECT id, min(depth) FROM up WHERE id <> %(i)s GROUP BY id "
            'ORDER BY min(depth), id COLLATE "C"', dict(i=id, g=self.graph, r=relation, l=limit))]

    def upsert_edge(self, source, relation, target, fields=None):
        self.db.execute("INSERT INTO gb_edge VALUES (%s, %s, %s, %s, %s) ON CONFLICT (graph, source, relation, target) "
                        "DO UPDATE SET fields = gb_edge.fields || excluded.fields",
                        (self.graph, source, relation, target, self.json(fields or {})))

    def count(self, source, relation, target, name, by=1):
        return self.db.execute(
            "INSERT INTO gb_edge VALUES (%(g)s, %(s)s, %(r)s, %(t)s, jsonb_build_object(%(n)s::text, %(by)s::numeric)) "
            "ON CONFLICT (graph, source, relation, target) DO UPDATE SET fields = gb_edge.fields || "
            "jsonb_build_object(%(n)s::text, coalesce((gb_edge.fields->>%(n)s)::numeric, 0) + %(by)s::numeric) "
            "RETURNING fields->%(n)s", dict(g=self.graph, s=source, r=relation, t=target, n=name, by=by)).fetchone()[0]

    def neighbours(self, id, relation=None, back=False):
        end = "target" if back else "source"
        found = self.db.execute(
            f'SELECT source, relation, target, fields FROM gb_edge WHERE graph = %s AND {end} = %s '
            'AND (%s::text IS NULL OR relation = %s) ORDER BY source COLLATE "C", relation COLLATE "C", target COLLATE "C"',
            (self.graph, id, relation, relation))
        return [{"source": s, "relation": r, "target": t, "fields": f} for s, r, t, f in found]

    def put(self, id, model, vector):
        self.db.execute("INSERT INTO gb_vector VALUES (%s, %s, %s, %s::vector) ON CONFLICT (graph, model, id) "
                        "DO UPDATE SET vector = excluded.vector", (self.graph, model, id, json.dumps(vector)))

    def nearest(self, model, vector, k=5):
        return [(i, float(c)) for i, c in self.db.execute(
            "SELECT id, 1 - (vector <=> %(v)s::vector) FROM gb_vector WHERE graph = %(g)s AND model = %(m)s "
            'ORDER BY vector <=> %(v)s::vector, id COLLATE "C" LIMIT %(k)s',
            dict(v=json.dumps(vector), g=self.graph, m=model, k=k))]

    def rows(self):
        get = lambda sql: self.db.execute(sql, (self.graph,)).fetchall()
        vectors = {}
        for model, id, vector in get('SELECT model, id, vector::text FROM gb_vector WHERE graph = %s ORDER BY model, id COLLATE "C"'):
            vectors.setdefault(model, []).append({"id": id, "vector": json.loads(vector)})
        return ([{"id": i, **d} for i, d in get('SELECT id, data FROM gb_node WHERE graph = %s ORDER BY id COLLATE "C"')],
                [{"source": s, "relation": r, "target": t, **({"fields": f} if f else {})} for s, r, t, f in
                 get('SELECT source, relation, target, fields FROM gb_edge WHERE graph = %s '
                     'ORDER BY source COLLATE "C", relation COLLATE "C", target COLLATE "C"')],
                vectors)
