"""Where a map and its approval state are kept. Files unless the instance says otherwise.

    store: files        # in ROOT/graphboard.yaml, which only the user writes

A store keeps five things for one map folder: the map itself (as YAML text), what waits for approval, the log, what is
needed to undo a save, and a mark that changes when it does. Sources and notes stay files in the folder: quotes are
checked against their lines. Another store is a class with Files' methods, added to KINDS; checking, approval and
history are the same over any of them."""

import json
from pathlib import Path

import yaml


class Files:
    """The map in map.yaml, the rest under .graphboard/."""

    def __init__(self, folder):
        self.folder = Path(folder)
        self.kept = self.folder / ".graphboard"

    def read(self):
        """The map as text, or None if there is none yet."""
        try:
            return (self.folder / "map.yaml").read_text()
        except FileNotFoundError:
            return None

    def write(self, text):
        """Replace the map: all of it, or nothing."""
        temp = self.folder / "map.yaml.tmp"
        temp.write_text(text)
        temp.replace(self.folder / "map.yaml")

    def mark(self):
        return ""                   # the folder's file times already say when it changed

    def queue(self):
        try:
            return json.loads((self.kept / "queue.json").read_text())
        except FileNotFoundError:
            return []

    def keep_queue(self, entries):
        self.kept.mkdir(parents=True, exist_ok=True)
        (self.kept / "queue.json").write_text(json.dumps(entries, indent=1, ensure_ascii=False, default=str))

    def add_log(self, entry):
        self.kept.mkdir(parents=True, exist_ok=True)
        with open(self.kept / "log.jsonl", "a") as f:
            f.write(json.dumps(entry, ensure_ascii=False, default=str) + "\n")

    def logged(self, last):
        """The latest LAST log entries, oldest first."""
        try:
            return [json.loads(l) for l in (self.kept / "log.jsonl").read_text().splitlines()[-last:]]
        except FileNotFoundError:
            return []

    def keep_undo(self, record):
        history = self.kept / "history"
        history.mkdir(parents=True, exist_ok=True)
        n = max((int(p.stem) for p in history.glob("*.json")), default=0) + 1
        (history / f"{n}.json").write_text(json.dumps(record, default=str))

    def last_undo(self):
        """(key, record) of the latest save that can be undone, or None."""
        last = max((self.kept / "history").glob("*.json"), key=lambda p: int(p.stem), default=None)
        return (last.name, json.loads(last.read_text())) if last else None

    def drop_undo(self, key):
        (self.kept / "history" / key).unlink()


KINDS = {"files": Files}


def of(folder):
    """The store for the map in FOLDER."""
    try:
        found = (yaml.safe_load((Path(folder).resolve().parent / "graphboard.yaml").read_text()) or {}).get("store")
    except FileNotFoundError:
        found = None
    except (OSError, yaml.YAMLError, AttributeError) as error:
        raise ValueError(f"graphboard.yaml: {error}")
    if (found or "files") not in KINDS:
        raise ValueError(f"graphboard.yaml: there is no store called {found!r}; there is {', '.join(KINDS)}")
    return KINDS[found or "files"](folder)
