"""The tests' boards, kept in memory (storage.in_memory), never in Cognee. Imported first by each test module.

loaded(FOLDER) puts FOLDER's board.yaml in its store, as a board that was there before its ledger began;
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
    if (folder / "board.yaml").is_file():
        storage.of(folder).write((folder / "board.yaml").read_text())
    return folder


def cognee_up():
    """Whether a Cognee at the default address lets this caller in (for the few tests that run graphboard in another
    process): with access control on, only with COGNEE_API_KEY set, as graphboard sends it."""
    import os
    import urllib.request
    key = os.environ.get("COGNEE_API_KEY")
    asked = urllib.request.Request(storage.DEFAULT + "/api/v1/datasets", headers={"X-Api-Key": key} if key else {})
    try:
        with urllib.request.urlopen(asked, timeout=2):
            return True
    except OSError:     # not there, or it refused (401)
        return False


def board(folder):
    """The board's text as kept."""
    return storage.of(folder).read()


def put(folder, text):
    """Change the board outside graphboard (as a hand edit was): the next write notices it."""
    storage.of(folder).write(text)


for _folder in sorted([*HERE.glob("examples/*"), *HERE.glob("catalogs/*")]):
    loaded(_folder)
