"""A board as nodes and edges in its Cognee dataset (Substrate S-249, docs/distro-check-2026-12-12.md).

Each item is a BoardItem node: its id is the slug's (one item is one node across a rename of its title), its name is
the slug, its title is embedded (Cognee's search finds it), and the item's fields are kept whole on the node, so the
board read back is the board written. Each link (a field whose value names another item) is an edge named after the
field, carrying the link's link_fields. One BoardDoc node keeps the rest of the board (domain, ontology, ...) and the
order of its types and items.

A save rewrites only what changed: an item whose fields changed, or that is new, is put again with every link that
touches it; an item no longer on the board goes, with its links. Items are compared by a digest of their fields.

    text = await read(name, user)          # the board as YAML, None if the dataset holds no board
    mark = await write(name, text, user)   # replace the board, all of it; returns the new mark
    await mark(name, user)                 # changes when the board does

Everything here runs in Cognee's process, inside the dataset's own databases (access control on, S-250)."""
import hashlib
import json
import uuid

import yaml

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

        _types = BoardItem, BoardDoc
    return _types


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
    BoardItem, BoardDoc = types()
    top, items = split(text)
    known = {s for _, s, _ in items}
    if len(known) != len(items):
        raise ValueError("an item's name is used twice")
    made, edges = {}, []
    for n, (kind, slug, fields) in enumerate(items):
        made[slug] = BoardItem(id=node_id(board, slug), board=board, name=slug, kind=kind,
                               title=str(fields.get("title") or slug), body=json.dumps(fields, ensure_ascii=False, default=str),
                               position=n, digest=digest([kind, n, fields]))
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
    return found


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
        put = [(str(made[s].id), str(made[t].id), r, {"relationship_name": r, **({"link_fields": json.dumps(f)} if f else {})})
               for s, r, t, f in edges if str(made[s].id) in again or str(made[t].id) in again]
        if changed:
            await add_data_points(changed, custom_edges=put or None)
    return doc.digest


def routes(router, get_authenticated_user):
    """GET and PUT /boards/{name}: the board in dataset NAME, as YAML."""
    from fastapi import Depends, HTTPException
    from pydantic import BaseModel

    class Board(BaseModel):
        text: str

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
