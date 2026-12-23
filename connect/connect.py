"""What a service holds, as tables in a folder that Graphboard watches (`watch folder`). dlt (Apache-2.0) asks the service: its pages,
its limits, its failures. Here is only which rows and which columns, from one file of settings (`example.json`), so a new service is a new file.

    python connect.py SETTINGS.json FOLDER [SECONDS]      # once, or again and again

A table is written whole beside the old one and then takes its place, so that nobody reads half of it. When the service cannot be read, or gives
nothing where there were rows, the old one stays, and the program says so: `FOLDER/.connected` has the moment of the last time that all went well.
"""
import csv
import json
import os
import re
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

# dlt tells its makers of each use unless it is told not to; before it is imported
os.environ["RUNTIME__DLTHUB_TELEMETRY"] = "false"
from dlt.sources.rest_api import rest_api_resources  # noqa: E402


def cell(row, path):
    for part in path.split("."):
        row = row.get(part) if isinstance(row, dict) else None
    if row is None:
        return ""
    if isinstance(row, bool):
        return "yes" if row else "no"
    # a day alone is what an expectation goes by
    day = re.fullmatch(r"(\d{4}-\d\d-\d\d)T\d\d:\d\d:\d\d\S*", row) if isinstance(row, str) else None
    return day[1] if day else re.sub(r"\s+", " ", str(row)).strip()


def rows(table, resources):
    known = {}
    for r in resources:
        for row in r:
            line = [cell(row, path) for path in table["columns"].values()]
            known.setdefault(line[0], line)      # the first column says which it is
    return list(known.values())


def write(path, header, lines, may_be_empty):
    if not lines and not may_be_empty and path.exists():
        raise RuntimeError(f"{path.name}: nothing came where there were rows")
    new = path.with_name(f".{path.name}")
    with new.open("w", newline="", encoding="utf-8") as f:
        csv.writer(f).writerows([header, *lines])
    if path.exists() and path.read_bytes() == new.read_bytes():
        new.unlink()                             # nothing new, so nobody has to read it again
    else:
        new.replace(path)


def once(settings, folder):
    # dlt guesses how pages follow each other when it is not told, and takes the first page for all when it cannot
    if "paginator" not in settings["source"].get("client", {}):
        raise ValueError("say how pages follow each other: source.client.paginator (single_page if there is one)")
    resources = {r.name: r for r in rest_api_resources(settings["source"])}
    made = {}
    for name, table in settings["tables"].items():
        if not re.fullmatch(r"\w[\w -]*", name):
            raise ValueError(f"not a name for a table: {name}")
        made[name] = rows(table, [resources[n] for n in table["from"]])
    for name, lines in made.items():             # all or none: tables refer to each other
        table = settings["tables"][name]
        write(folder / f"{name}.csv", list(table["columns"]), lines, table.get("may_be_empty", False))
    (folder / ".connected").write_text(datetime.now(timezone.utc).isoformat(timespec="seconds") + "\n")
    return {name: len(lines) for name, lines in made.items()}


def main(args):
    folder, seconds = Path(args[1]), int(args[2]) if len(args) > 2 else None
    while True:
        try:
            print(json.dumps(once(json.loads(Path(args[0]).read_text()), folder)), flush=True)
        except Exception as e:                   # noqa: BLE001  a service has many ways to fail, and the next time may be good
            print(f"not read: {type(e).__name__}: {str(e)[:400]}", file=sys.stderr, flush=True)
            if seconds is None:
                return 1
        if seconds is None:
            return 0
        time.sleep(seconds)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
