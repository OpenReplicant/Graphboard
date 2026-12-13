"""The tests' boards, kept in memory (storage.in_memory), never in Cognee. Imported first by each test module.

loaded(FOLDER) puts FOLDER's board.yaml (or map.yaml) in its store, as a board that was there before its ledger began;
the shipped boards (examples/, catalogs/) are loaded on import, since tests read them in place."""
import atexit
import os
import shutil
import tempfile
from pathlib import Path

import storage

HERE = Path(__file__).resolve().parent
storage.in_memory()
_runtime = tempfile.mkdtemp(prefix="graphboard-tests-")       # the boards' lock files, gone when the tests end
os.environ["XDG_RUNTIME_DIR"] = _runtime
atexit.register(shutil.rmtree, _runtime, True)


def loaded(folder):
    folder = Path(folder)
    for name in ("board.yaml", "map.yaml"):
        if (folder / name).is_file():
            storage.of(folder).write((folder / name).read_text())
            break
    return folder


def cognee_up():
    """Whether a Cognee answers at the default address (for the few tests that run graphboard in another process)."""
    import urllib.request
    try:
        with urllib.request.urlopen(storage.DEFAULT + "/health", timeout=1):
            return True
    except OSError:
        return False


def board(folder):
    """The board's text as kept."""
    return storage.of(folder).read()


def put(folder, text):
    """Change the board outside graphboard (as a hand edit was): the next write notices it."""
    storage.of(folder).write(text)


for _folder in sorted([*HERE.glob("examples/*"), *HERE.glob("catalogs/*")]):
    loaded(_folder)
