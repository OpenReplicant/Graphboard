"""Where a board and everything about it is kept: its Cognee dataset, on this computer (S-249, the distro).

    cognee: http://127.0.0.1:8096       # in ROOT/graphboard.yaml, which only the user writes; this is the default

The dataset (dataset() names it, one per board folder) holds the board, each item a node and each link an edge
(graphboard_cognee/board.py), and the rest of its state beside it: named JSON values (what waits for approval, undo, an
agent's window, an archived item) and numbered lines (the ledger, see lines, the chat). Nothing of this is a file. A
board written as a file comes in through `graphboard.py ingest` and goes out through `graphboard.py export`; the folder
keeps what the board cites (material/, notes/) and client.yaml until those move into the dataset too.

Locks are files in the runtime folder (runtime()): they say which process on this computer is writing, which is not the
board's state. With COGNEE_API_KEY set (Cognee's access control, S-250) it goes as X-Api-Key.

Memory is the same store in this process, for what must not touch the board (ledger.replay) and for the tests:
`with storage.scratch(folder):` keeps that folder's board in memory until the block ends; in_memory() keeps them all."""

import contextlib
import hashlib
import json
import os
import re
import tempfile
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

import yaml

DEFAULT = "http://127.0.0.1:8096"


class Gap(ValueError):
    """A line numbered other than its stream's next: another writer got there first."""


class Stay(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def send(url, body=None, method=None, form=None):
    """JSON from a server on this computer: no proxy, and no following it elsewhere. FORM: [(name, text)], sent as
    multipart/form-data. With COGNEE_API_KEY set (Cognee with access control on), it goes as X-Api-Key."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), Stay)
    headers, data = {"content-type": "application/json"}, None if body is None else json.dumps(body).encode()
    if form is not None:
        bound = "gb" + uuid.uuid4().hex
        data = b"".join(f'--{bound}\r\ncontent-disposition: form-data; name="{n}"\r\n\r\n{v}\r\n'.encode() for n, v in form)
        data += f"--{bound}--\r\n".encode()
        headers = {"content-type": f"multipart/form-data; boundary={bound}"}
    if os.environ.get("COGNEE_API_KEY"):
        headers["X-Api-Key"] = os.environ["COGNEE_API_KEY"]
    request = urllib.request.Request(url, data, headers, method=method)
    with opener.open(request, timeout=600) as reply:
        text = reply.read()
    return json.loads(text) if text.strip() else None


def _slug(text):
    return re.sub(r"[^a-z0-9]+", "-", str(text).lower()).strip("-")[:60]          # as graphboard.slugify


def dataset(folder):
    """The Cognee dataset that holds the board in FOLDER."""
    folder = Path(folder).resolve()
    return f"gb_{_slug(folder.parent.name)}_{_slug(folder.name)}"[:100]


def url(folder):
    """Cognee's server for the boards beside FOLDER: graphboard.yaml's cognee, else DEFAULT. Only this computer."""
    try:
        found = yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}
    except FileNotFoundError:
        found = {}
    except (OSError, yaml.YAMLError) as error:
        raise ValueError(f"graphboard.yaml: {error}")
    if not isinstance(found, dict):
        raise ValueError("graphboard.yaml: not a mapping")
    if "store" in found:
        raise ValueError(f"graphboard.yaml: store is gone; boards are kept in Cognee (cognee: URL, default {DEFAULT})")
    if isinstance(found.get("recall"), dict) and "cognee" in found["recall"]:
        raise ValueError("graphboard.yaml: recall.cognee moved; name the server as cognee: URL, at the top")
    said = str(found.get("cognee") or DEFAULT).rstrip("/")
    if urllib.parse.urlsplit(said).hostname not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError("graphboard.yaml: cognee must be on this computer; the boards are kept there")
    return said


def runtime():
    """Where this computer's locks go."""
    base = os.environ.get("XDG_RUNTIME_DIR") or os.path.join(tempfile.gettempdir(), f"graphboard-{os.getuid()}")
    path = Path(base) / "graphboard"
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    return path


def lock_file(folder, name):
    """The lock NAME for the board in FOLDER (write: one writer; ledger: one append at a time)."""
    return runtime() / f"{dataset(folder)}.{name}.lock"


class Store:
    """What a board store does beyond read, write, mark, get, put, drop, keys and lines; Cognee and Memory differ only
    in where."""

    def queue(self):
        return self.get("queue") or []

    def keep_queue(self, entries):
        self.put("queue", entries)

    def keep_undo(self, record):
        found = self.keys("undo/")
        n = max((int(k.split("/")[1]) for k in found), default=0) + 1
        self.put(f"undo/{n:09d}", record)

    def last_undo(self):
        """(key, record) of the latest save that can be undone, or None."""
        found = self.keys("undo/")
        return (found[-1], self.get(found[-1])) if found else None

    def drop_undo(self, key):
        self.drop(key)

    def set_schema(self, spec):
        """Keep SPEC (graphboard.words_spec) as the dataset's graph schema; nothing is sent when it is what was."""
        if _sent.get(self.key) != spec:
            self._send_schema(spec)
            _sent[self.key] = spec


class Cognee(Store):
    """The board in its dataset on Cognee's server, through graphboard_cognee's /graphboard/v1/boards routes."""

    def __init__(self, folder, where):
        self.folder, self.url, self.key = Path(folder), where, f"{where} {dataset(folder)}"
        self.base = f"{where}/graphboard/v1/boards/{urllib.parse.quote(dataset(folder))}"

    def _board(self):
        try:
            return send(self.base)
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return None
            raise

    def read(self):
        """The board as YAML text, or None if there is none yet."""
        got = self._board()
        return got["text"] if got else None

    def write(self, text):
        """Replace the board: all of it, or nothing."""
        send(self.base, {"text": text}, method="PUT")

    def mark(self):
        """Changes when the board does."""
        got = self._board()
        return got["mark"] if got else ""

    def get(self, key):
        return send(f"{self.base}/kept/{key}")["value"]

    def put(self, key, value):
        send(f"{self.base}/kept/{key}", {"value": value}, method="PUT")

    def drop(self, key):
        send(f"{self.base}/kept/{key}", method="DELETE")

    def keys(self, prefix=""):
        return send(f"{self.base}/kept?prefix={urllib.parse.quote(prefix)}") or []

    def lines(self, stream, since=0):
        return send(f"{self.base}/lines/{stream}?since={int(since)}") or []

    def add_line(self, stream, n, line):
        try:
            send(f"{self.base}/lines/{stream}", {"n": n, "line": line}, method="POST")
        except urllib.error.HTTPError as error:
            if error.code == 409:
                raise Gap(error.read().decode(errors="replace")) from None
            raise

    def set_line(self, stream, n, line):
        send(f"{self.base}/lines/{stream}/{n}", {"line": line}, method="PUT")

    def _send_schema(self, spec):
        send(f"{self.base}/schema", {"schema": spec}, method="PUT")

    def schema(self):
        return send(f"{self.base}/schema")["schema"]


class Memory(Store):
    """The same, in this process: nothing outlives it."""

    def __init__(self, folder):
        self.folder, self.text, self.kept, self.streams, self.spec = Path(folder), None, {}, {}, None
        self.key = id(self)

    def read(self):
        return self.text

    def write(self, text):
        if not isinstance(yaml.safe_load(text or "") or {}, dict):     # as the server refuses it
            raise ValueError("a board is a mapping")
        self.text = text

    def mark(self):
        return hashlib.sha256(self.text.encode()).hexdigest()[:32] if self.text is not None else ""

    def get(self, key):
        return json.loads(self.kept[key]) if key in self.kept else None

    def put(self, key, value):
        self.kept[key] = json.dumps(value, ensure_ascii=False, default=str)

    def drop(self, key):
        self.kept.pop(key, None)

    def keys(self, prefix=""):
        return sorted(k for k in self.kept if k.startswith(prefix))

    def lines(self, stream, since=0):
        return [json.loads(l) for l in self.streams.get(stream, [])[int(since):]]

    def add_line(self, stream, n, line):
        found = self.streams.setdefault(stream, [])
        if n != len(found) + 1:
            raise Gap(f"{stream}: line {n} where {len(found) + 1} was due")
        found.append(json.dumps(line, ensure_ascii=False, default=str))

    def set_line(self, stream, n, line):
        self.streams[stream][n - 1] = json.dumps(line, ensure_ascii=False, default=str)

    def _send_schema(self, spec):
        self.spec = json.loads(json.dumps(spec))

    def schema(self):
        return self.spec


_scratch = {}
_sent = {}          # store key -> the schema last sent from this process
_all = None             # in_memory(): every folder's store, in this process


def in_memory():
    """From now on every board in this process is kept in memory, none in Cognee (the tests)."""
    global _all
    _all = {}


@contextlib.contextmanager
def scratch(folder):
    """Keep the board in FOLDER in memory (Memory) while the block runs. Yields its store."""
    key = str(Path(folder).resolve())
    _scratch[key] = Memory(folder)
    try:
        yield _scratch[key]
    finally:
        _scratch.pop(key, None)


def of(folder):
    """The store for the board in FOLDER."""
    key = str(Path(folder).resolve())
    if key in _scratch:
        return _scratch[key]
    if _all is not None:
        return _all.setdefault(key, Memory(folder))
    return Cognee(folder, url(folder))
