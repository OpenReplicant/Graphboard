"""A board as nodes and edges in its Cognee dataset (Substrate S-249, docs/distro-check-2026-12-12.md).

Each item is a BoardItem node: its id is the slug's (one item is one node across a rename of its title), its name is
the slug, its title is embedded (Cognee's search finds it), and the item's fields are kept whole on the node, so the
board read back is the board written. Each link (a field whose value names another item) is an edge named after the
field, carrying the link's link_fields. One BoardDoc node keeps the rest of the board (domain, ontology, ...) and the
order of its types and items. An item's node carries graphboard's address for it (urn:graphboard:<board>:item:<name>) as its
ontology_uri, and each edge graphboard's address for its relation as its predicate_uri, so Cognee's own SPARQL
(POST /api/v1/datasets/{id}/sparql) names items and links as graphboard's query does.

A save rewrites only what changed: an item whose fields changed, or that is new, is put again with every link that
touches it; an item no longer on the board goes, with its links. Items are compared by a digest of their fields.

    text = await read(name, user)          # the board as YAML, None if the dataset holds no board
    mark = await write(name, text, user)   # replace the board, all of it; returns the new mark
    await mark(name, user)                 # changes when the board does
    await near(name, query, top, user)     # [(likeness, item name)], nearest in meaning to QUERY first
    await set_schema(name, spec, user)     # the board's words as the dataset's graph schema; True if it changed
    await schema_of(dataset_id)            # that schema, or None (the graph step reads it)

The rest of the board's state is in the same dataset, in the graph only (nothing of it is embedded): named JSON values
(BoardKept: what waits for approval, undo, an agent's window, an archived item) and numbered lines (BoardLine: the
ledger, an agent's see lines, the chat), each stream numbered 1, 2, ... with no gap.

    await kept(name, key, user) / keep(name, key, value, user) / unkeep(name, key, user) / keys(name, prefix, user)
    await lines(name, stream, since, user) / add_line(name, stream, n, line, user) / set_line(name, stream, n, line, user)

Everything here runs in Cognee's process, inside the dataset's own databases (access control on, S-250)."""
import hashlib
import json
import uuid

from urllib.parse import quote

import yaml

NS = "urn:graphboard:"                       # graph.py's addresses: item:<name>, and <relation>
NOT_LINKS = {"title", "description", "evidence", "proof", "derive", "link_fields", "status", "kind", "date"}
SPACE = uuid.UUID("6f0b6f9e-2b55-4a8e-9d55-6a1c0b0a7d11")   # graphboard's namespace for node ids

_types = None


def types():
    """BoardItem and BoardDoc, made once Cognee is importable."""
    global _types
    if _types is None:
        from cognee.infrastructure.engine import DataPoint

        class BoardItem(DataPoint):
            board: str
            name: str
            kind: str
            title: str
            body: str
            position: int
            digest: str
            metadata: dict = {"index_fields": ["title"]}

        class BoardDoc(DataPoint):
            board: str
            name: str
            body: str
            order: str
            digest: str
            metadata: dict = {"index_fields": []}

        class BoardKept(DataPoint):
            board: str
            slot: str               # board|key: what get_node_ids_by_property looks up
            key: str
            value: str
            metadata: dict = {"index_fields": []}

        class BoardLine(DataPoint):
            board: str
            slot: str               # board|stream
            stream: str
            n: int
            line: str
            metadata: dict = {"index_fields": []}

        _types = BoardItem, BoardDoc, BoardKept, BoardLine
    return _types


def item_iri(board, slug):
    """graphboard's address for an item: urn:graphboard:<board>:item:<name>, the board its dataset (graph.item_iri)."""
    return NS + quote(board, safe="-_.") + ":item:" + quote(slug, safe="-_.")


def relation_iri(relation):
    return NS + quote(relation, safe="-_.")


def node_id(board, slug):
    return uuid.uuid5(SPACE, f"{board}\0{slug}")


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False, default=str).encode()).hexdigest()[:32]


def split(text):
    """(the board without its items, [(type, slug, fields)] in order)."""
    doc = yaml.safe_load(text or "") or {}
    if not isinstance(doc, dict):
        raise ValueError("a board is a mapping")
    groups = doc.pop("items", None) or {}
    items = [(str(t), str(s), f or {}) for t, group in groups.items() for s, f in (group or {}).items()]
    return doc, items


def links(slug, fields, known):
    """[(relation, target, link fields)] that the item SLUG's FIELDS make: a value that names an item in KNOWN."""
    extra = fields.get("link_fields") if isinstance(fields.get("link_fields"), dict) else {}
    out = []
    for key, value in fields.items():
        if key in NOT_LINKS:
            continue
        for target in value if isinstance(value, list) else [value]:
            if isinstance(target, str) and target in known and target != slug:
                out.append((key, target, extra.get(f"{key}:{target}") or {}))
    return out


def nodes_of(board, text):
    """(BoardDoc, {slug: BoardItem}, [(source slug, relation, target slug, link fields)])."""
    BoardItem, BoardDoc = types()[:2]
    top, items = split(text)
    known = {s for _, s, _ in items}
    if len(known) != len(items):
        raise ValueError("an item's name is used twice")
    made, edges = {}, []
    for n, (kind, slug, fields) in enumerate(items):
        made[slug] = BoardItem(id=node_id(board, slug), board=board, name=slug, kind=kind, ontology_uri=item_iri(board, slug),
                               title=str(fields.get("title") or slug), body=json.dumps(fields, ensure_ascii=False, default=str),
                               position=n, digest=digest([kind, n, fields, item_iri(board, slug)]))
        edges += [(slug, r, t, f) for r, t, f in links(slug, fields, known)]
    order = [kind for kind in dict.fromkeys(k for k, _, _ in items)]
    doc = BoardDoc(id=node_id(board, "\0board"), board=board, name=board, body=json.dumps(top, ensure_ascii=False, default=str),
                   order=json.dumps(order), digest=digest([top, order, sorted(i.digest for i in made.values())]))
    return doc, made, edges


def props(row):
    """A node row from the graph engine as one flat mapping."""
    out = dict(row)
    inner = out.pop("properties", None)
    if isinstance(inner, str):
        inner = json.loads(inner)
    out.update(inner or {})
    return out


async def _stored(board):
    """{id: properties} of this board's nodes in the current dataset's graph."""
    from cognee.infrastructure.databases.graph import get_graph_engine
    graph = await get_graph_engine()
    ids = await graph.get_node_ids_by_property(["BoardItem", "BoardDoc"], "board", [board])
    return {str(props(r)["id"]): props(r) for r in (await graph.get_nodes(ids) if ids else [])}


async def _dataset(name, user, create):
    from cognee.modules.data.methods import get_authorized_dataset_by_name, create_authorized_dataset
    found = await get_authorized_dataset_by_name(name, user, "write" if create else "read")
    if found is None and create:
        found = await create_authorized_dataset(name, user)
        await _share_with_agents(found, user)
    return found


async def _share_with_agents(dataset, user):
    """A board a person makes reaches the agents they made in Cognee (Substrate's agent has its own user, S-310): they
    read and write it, and never delete or share it. Without this an agent asking for the board by name would find
    none and make a second dataset of that name. Cognee shares a dataset an agent makes with its person itself, and an
    agent has no agents of its own."""
    from cognee.modules.users.methods import get_user_agents
    from cognee.modules.users.permissions.methods import give_permission_on_dataset
    for agent in await get_user_agents(user.id):
        for permission in ("read", "write"):
            await give_permission_on_dataset(agent, dataset.id, permission)


async def read(name, user):
    """The board kept in dataset NAME, as YAML text; None if there is none."""
    import graphboard
    from cognee.context_global_variables import set_database_global_context_variables
    dataset = await _dataset(name, user, create=False)
    if dataset is None:
        return None
    async with set_database_global_context_variables(dataset.id, dataset.owner_id):
        stored = await _stored(name)
    docs = [n for n in stored.values() if n.get("type") == "BoardDoc"]
    if not docs:
        return None
    top, order = json.loads(docs[0]["body"]), json.loads(docs[0]["order"])
    items = sorted((n for n in stored.values() if n.get("type") == "BoardItem"), key=lambda n: int(n["position"]))
    groups = {kind: {} for kind in order}
    for n in items:
        groups.setdefault(n["kind"], {})[n["name"]] = json.loads(n["body"])
    board = {**top, "items": groups} if groups else top
    return yaml.dump(board, Dumper=graphboard.Written, sort_keys=False, allow_unicode=True, width=120)


async def mark(name, user):
    from cognee.context_global_variables import set_database_global_context_variables
    dataset = await _dataset(name, user, create=False)
    if dataset is None:
        return ""
    async with set_database_global_context_variables(dataset.id, dataset.owner_id):
        stored = await _stored(name)
    return next((n["digest"] for n in stored.values() if n.get("type") == "BoardDoc"), "")


async def write(name, text, user):
    """Replace the board in dataset NAME (made if missing) by TEXT. Returns the new mark."""
    from cognee.context_global_variables import set_database_global_context_variables
    from cognee.infrastructure.databases.graph import get_graph_engine
    from cognee.infrastructure.databases.vector import get_vector_engine
    from cognee.tasks.storage import add_data_points
    doc, made, edges = nodes_of(name, text)
    dataset = await _dataset(name, user, create=True)
    async with set_database_global_context_variables(dataset.id, dataset.owner_id):
        stored = await _stored(name)
        wanted = {str(n.id): n for n in [doc, *made.values()]}
        changed = [n for i, n in wanted.items() if stored.get(i, {}).get("digest") != n.digest]
        gone = [i for i in stored if i not in wanted]
        again = {str(n.id) for n in changed}
        graph = await get_graph_engine()
        if gone or again & set(stored):
            old = [i for i in [*gone, *again] if i in stored]
            await graph.delete_nodes(old)
            old_items = [uuid.UUID(i) for i in old if stored[i].get("type") == "BoardItem"]
            if old_items:
                await get_vector_engine().delete_data_points("BoardItem_title", old_items)
        put = [(str(made[s].id), str(made[t].id), r, {"relationship_name": r, "predicate_uri": relation_iri(r), **({"link_fields": json.dumps(f)} if f else {})})
               for s, r, t, f in edges if str(made[s].id) in again or str(made[t].id) in again]
        if changed:
            await add_data_points(changed, custom_edges=put or None)
    return doc.digest


async def near(name, query, top, user):
    """[(likeness 0..1, item name)]: the board's items whose titles are nearest in meaning to QUERY, nearest first."""
    from cognee.context_global_variables import set_database_global_context_variables
    from cognee.infrastructure.databases.graph import get_graph_engine
    from cognee.infrastructure.databases.vector import get_vector_engine
    dataset = await _dataset(name, user, create=False)
    if dataset is None:
        return []
    async with set_database_global_context_variables(dataset.id, dataset.owner_id):
        hits = await get_vector_engine().search("BoardItem_title", query, None, top)
        rows = await (await get_graph_engine()).get_nodes([str(h.id) for h in hits]) if hits else []
    names = {str(props(r)["id"]): props(r).get("name") for r in rows}
    return [(round(max(0.0, 1 - float(h.score)), 3), names[str(h.id)]) for h in hits if names.get(str(h.id))]


async def schema_of(dataset_id):
    """The graph schema stored for dataset DATASET_ID (a GraphSchemaSpec as Cognee's GET /schema gives it), or None."""
    from sqlalchemy import select
    from cognee.infrastructure.databases.relational import get_relational_engine
    from cognee.modules.data.models import DatasetConfiguration
    async with get_relational_engine().get_async_session() as session:
        config = await session.scalar(select(DatasetConfiguration).where(DatasetConfiguration.dataset_id == dataset_id))
    return config.graph_schema if config else None


async def set_schema(name, spec, user):
    """Keep SPEC as dataset NAME's graph schema, where Cognee's PUT /api/v1/datasets/{id}/schema keeps one (its custom
    prompt is left as it is). SPEC is checked as Cognee checks a schema. Returns whether it changed."""
    from sqlalchemy import select
    from cognee.infrastructure.databases.relational import get_relational_engine
    from cognee.modules.data.models import DatasetConfiguration
    from cognee.modules.graph_models import GraphSchemaSpec
    spec = GraphSchemaSpec.model_validate(spec).model_dump(by_alias=True, exclude_none=True)
    dataset = await _dataset(name, user, create=True)
    async with get_relational_engine().get_async_session() as session:
        config = await session.scalar(select(DatasetConfiguration).where(DatasetConfiguration.dataset_id == dataset.id))
        if config is not None and config.graph_schema == spec:
            return False
        if config is None:
            session.add(DatasetConfiguration(dataset_id=dataset.id, graph_schema=spec))
        else:
            config.graph_schema = spec
        await session.commit()
    return True


class Gap(ValueError):
    """A line numbered other than the stream's next."""


async def _in(name, user, create, work):
    """WORK() inside dataset NAME's databases; None when it does not exist and CREATE is false."""
    from cognee.context_global_variables import set_database_global_context_variables
    dataset = await _dataset(name, user, create=create)
    if dataset is None:
        return None
    async with set_database_global_context_variables(dataset.id, dataset.owner_id):
        return await work()


async def _rows(kind, slot):
    from cognee.infrastructure.databases.graph import get_graph_engine
    graph = await get_graph_engine()
    ids = await graph.get_node_ids_by_property([kind], "slot", [slot])
    return [props(r) for r in (await graph.get_nodes(ids) if ids else [])]


async def _put(point):
    """Put POINT, replacing a node with its id."""
    from cognee.tasks.storage import add_data_points
    await add_data_points([point], graph_only=True, replace_nodes=True)


async def kept(name, key, user):
    """The JSON value kept under KEY, or None."""
    async def work():
        found = await _rows("BoardKept", f"{name}|{key}")
        return json.loads(found[0]["value"]) if found else None
    return await _in(name, user, False, work)


async def keep(name, key, value, user):
    BoardKept = types()[2]
    point = BoardKept(id=node_id(name, f"\0kept\0{key}"), board=name, slot=f"{name}|{key}", key=key,
                      value=json.dumps(value, ensure_ascii=False, default=str))
    await _in(name, user, True, lambda: _put(point))


async def unkeep(name, key, user):
    from cognee.infrastructure.databases.graph import get_graph_engine

    async def work():
        await (await get_graph_engine()).delete_nodes([str(node_id(name, f"\0kept\0{key}"))])
    await _in(name, user, False, work)


async def keys(name, prefix, user):
    """The keys kept that start with PREFIX, sorted."""
    from cognee.infrastructure.databases.graph import get_graph_engine

    async def work():
        graph = await get_graph_engine()
        ids = await graph.get_node_ids_by_property(["BoardKept"], "board", [name])
        rows = [props(r) for r in (await graph.get_nodes(ids) if ids else [])]
        return sorted(r["key"] for r in rows if str(r.get("key", "")).startswith(prefix))
    return await _in(name, user, False, work) or []


async def lines(name, stream, since, user):
    """The lines of STREAM numbered after SINCE, in order."""
    async def work():
        rows = await _rows("BoardLine", f"{name}|{stream}")
        return [json.loads(r["line"]) for r in sorted(rows, key=lambda r: int(r["n"])) if int(r["n"]) > since]
    return await _in(name, user, False, work) or []


async def add_line(name, stream, n, line, user):
    """Add LINE as number N of STREAM; raises Gap unless N is the stream's next number."""
    BoardLine = types()[3]

    async def work():
        rows = await _rows("BoardLine", f"{name}|{stream}")
        if n != len(rows) + 1:
            raise Gap(f"{stream}: line {n} where {len(rows) + 1} was due")
        await _put(BoardLine(id=node_id(name, f"\0line\0{stream}\0{n}"), board=name, slot=f"{name}|{stream}",
                             stream=stream, n=n, line=json.dumps(line, ensure_ascii=False, default=str)))
    await _in(name, user, True, work)


async def set_line(name, stream, n, line, user):
    """Replace line N of STREAM (a body dropped by compaction or forgetting); raises Gap if there is no such line."""
    BoardLine = types()[3]

    async def work():
        rows = await _rows("BoardLine", f"{name}|{stream}")
        if not 1 <= n <= len(rows):
            raise Gap(f"{stream}: there is no line {n}")
        await _put(BoardLine(id=node_id(name, f"\0line\0{stream}\0{n}"), board=name, slot=f"{name}|{stream}",
                             stream=stream, n=n, line=json.dumps(line, ensure_ascii=False, default=str)))
    await _in(name, user, False, work)


def routes(router, get_authenticated_user):
    """In dataset NAME:
    GET, PUT /boards/{name}                       the board as YAML: {text, mark}; {text}
    POST /boards/{name}/near                      {query, top}: [{likeness, name}]
    GET /boards/{name}/kept?prefix=               the keys kept
    GET, PUT, DELETE /boards/{name}/kept/{key}    {value}; {value}; -
    GET /boards/{name}/lines/{stream}?since=N     [line]
    POST /boards/{name}/lines/{stream}            {n, line}: 409 unless N is the next number
    PUT /boards/{name}/lines/{stream}/{n}         {line}: replace a line that is there
    GET, PUT /boards/{name}/schema                {schema}; {schema}: the board's words (a graph-model spec)"""
    from typing import Any

    from fastapi import Depends, HTTPException
    from pydantic import BaseModel, Field

    class Value(BaseModel):
        value: Any = None

    class Line(BaseModel):
        n: int
        line: dict

    class Again(BaseModel):
        line: dict

    @router.get("/boards/{name}/kept")
    async def list_kept(name: str, prefix: str = "", user=Depends(get_authenticated_user)):
        return await keys(name, prefix, user)

    @router.get("/boards/{name}/kept/{key:path}")
    async def get_kept(name: str, key: str, user=Depends(get_authenticated_user)):
        return {"value": await kept(name, key, user)}

    @router.put("/boards/{name}/kept/{key:path}")
    async def put_kept(name: str, key: str, body: Value, user=Depends(get_authenticated_user)):
        await keep(name, key, body.value, user)
        return {}

    @router.delete("/boards/{name}/kept/{key:path}")
    async def delete_kept(name: str, key: str, user=Depends(get_authenticated_user)):
        await unkeep(name, key, user)
        return {}

    @router.get("/boards/{name}/lines/{stream}")
    async def get_lines(name: str, stream: str, since: int = 0, user=Depends(get_authenticated_user)):
        return await lines(name, stream, since, user)

    @router.post("/boards/{name}/lines/{stream}")
    async def post_line(name: str, stream: str, body: Line, user=Depends(get_authenticated_user)):
        try:
            await add_line(name, stream, body.n, body.line, user)
        except Gap as error:
            raise HTTPException(409, str(error))
        return {}

    @router.put("/boards/{name}/lines/{stream}/{n}")
    async def put_line(name: str, stream: str, n: int, body: Again, user=Depends(get_authenticated_user)):
        try:
            await set_line(name, stream, n, body.line, user)
        except Gap as error:
            raise HTTPException(404, str(error))
        return {}

    class Board(BaseModel):
        text: str

    class Near(BaseModel):
        query: str
        top: int = 10

    @router.post("/boards/{name}/near")
    async def near_board(name: str, body: Near, user=Depends(get_authenticated_user)):
        return [{"likeness": score, "name": item} for score, item in await near(name, body.query, body.top, user)]

    class Schema(BaseModel):
        schema_: dict = Field(alias="schema")

    @router.get("/boards/{name}/schema")
    async def get_schema(name: str, user=Depends(get_authenticated_user)):
        dataset = await _dataset(name, user, create=False)
        return {"schema": await schema_of(dataset.id) if dataset else None}

    @router.put("/boards/{name}/schema")
    async def put_schema(name: str, body: Schema, user=Depends(get_authenticated_user)):
        from pydantic import ValidationError
        try:
            return {"changed": await set_schema(name, body.schema_, user)}
        except ValidationError as error:
            raise HTTPException(422, str(error)[:2000])

    @router.get("/boards/{name}")
    async def get_board(name: str, user=Depends(get_authenticated_user)):
        text = await read(name, user)
        if text is None:
            raise HTTPException(404, f"no board in dataset {name}")
        return {"text": text, "mark": await mark(name, user)}

    @router.put("/boards/{name}")
    async def put_board(name: str, body: Board, user=Depends(get_authenticated_user)):
        try:
            return {"mark": await write(name, body.text, user)}
        except (ValueError, yaml.YAMLError) as error:
            raise HTTPException(400, str(error))
