"""What a service or a database holds, as tables in a folder that Graphboard watches (`watch folder`). dlt (Apache-2.0) asks: a service's pages,
its limits, its failures, its sign-in. Here is only which rows and which columns, from one file of settings (`example.json`, `services/`), so a
new service is a new file. A key is never in that file: it names the file or the environment variable that holds it.

    python connect.py SETTINGS.json FOLDER [SECONDS]      # once, or again and again

A table is written whole beside the old one and then takes its place, so that nobody reads half of it. When the service cannot be read, or gives
nothing where there were rows, the old one stays, and the program says so: `FOLDER/.connected` has the moment of the last time that all went well.
Where only what is new was asked for, `FOLDER/.since.json` says from when to ask next.
"""
import copy
import csv
import hashlib
import json
import os
import re
import ssl
import sys
import time
from datetime import date, datetime, timezone
from pathlib import Path
from urllib.parse import urlsplit

# before dlt is imported: it tells its makers of each use unless it is told not to; and no answer of a service, which may hold the key, is printed
os.environ["RUNTIME__DLTHUB_TELEMETRY"] = "false"
os.environ["RUNTIME__HTTP_SHOW_ERROR_BODY"] = "false"
os.environ["RUNTIME__LOG_LEVEL"] = "WARNING"
# not orjson, which dlt takes otherwise: it has flaws with no fixed release (docs/run.md). The image sets this too.
os.environ.setdefault("DLT_USE_JSON", "simplejson")
from dlt.sources.helpers.requests.retry import Client  # noqa: E402
from dlt.sources.helpers.rest_client.auth import APIKeyAuth, BearerTokenAuth, HttpBasicAuth, OAuth2ClientCredentials  # noqa: E402
from dlt.sources.rest_api import rest_api_resources  # noqa: E402

csv.field_size_limit(sys.maxsize)        # a table that is read again may hold long texts

# each kind of sign-in: dlt's class, the fields that are keys, and the other fields
SIGN_INS = {
    "bearer": (BearerTokenAuth, {"token"}, set()),
    "api_key": (APIKeyAuth, {"api_key"}, {"name", "location"}),
    "http_basic": (HttpBasicAuth, {"password"}, {"username"}),
    "oauth2_client_credentials": (OAuth2ClientCredentials, {"client_secret"},
                                  {"client_id", "access_token_url", "access_token_request_data", "default_token_expiration"}),
}
# names of headers and parameters that hold a key: those belong in `auth`, not in the settings
KEY_NAMES = re.compile(r"authorization|cookie|secret|password|api[-_]?key|access[-_]?key|[-_]token$|^token$", re.I)


def reference(value, what):
    """What `{"env": NAME}` or `{"file": PATH}` holds. An error names the place, never what is there."""
    if not (isinstance(value, dict) and len(value) == 1 and next(iter(value)) in ("env", "file")):
        raise ValueError(f'{what}: name where it is, {{"file": PATH}} or {{"env": NAME}}, and never write it here')
    (kind, name), = value.items()
    if kind == "env":
        found = os.environ.get(name, "")
    else:
        try:
            found = Path(name).read_text(encoding="utf-8")
        except UnicodeDecodeError:
            raise ValueError(f"{what}: {name} is not text") from None
    found = found.strip()
    # anything else would be repeated back by whatever refuses it, in a shape that is not recognized
    if not re.fullmatch(r"[ -~]+", found):
        raise ValueError(f"{what}: nothing usable in {kind} {name} (one line of plain characters)")
    return found


def origin(url):
    u = urlsplit(url)
    return u.scheme, u.hostname, u.port or (443 if u.scheme == "https" else 80)


def session_for(url, keyed=True):
    """A session of dlt's that sends to the address of `url` and nowhere else, neither after a redirect nor to a next page: what a
    service answers does not say what else on this network is asked. With a key, that address is https unless it is this machine."""
    home = origin(url)
    if keyed and home[0] != "https" and home[1] not in ("127.0.0.1", "localhost", "::1"):
        raise ValueError(f"a key goes over https only: {home[0]}://{home[1]}")
    session = Client(raise_for_status=False).session
    send = session.send

    def only_home(request, **kwargs):
        to = origin(request.url)
        if to != home:
            why = "the address that the key is for" if keyed else "base_url's"
            raise RuntimeError(f"not followed: {to[0]}://{to[1]}:{to[2]} is not {why}")
        return send(request, **kwargs)
    session.send = only_home
    return session


def signed_in(client, secrets):
    """`client` with dlt's sign-in made from `auth`, and a session that keeps the key at home. `secrets` gets what it signs in with."""
    said = dict(client["auth"]) if isinstance(client["auth"], dict) else {}
    kind = said.pop("type", None)
    if kind not in SIGN_INS:
        raise ValueError(f"source.client.auth.type is one of: {', '.join(SIGN_INS)}")
    cls, keys, others = SIGN_INS[kind]
    if set(said) - keys - others or keys - set(said):
        raise ValueError(f"{kind} takes {', '.join(sorted(keys | others))}")
    for field, value in said.items():
        if field in keys:
            said[field] = reference(value, field)
            secrets.add(said[field])
        elif field in ("username", "client_id") and isinstance(value, dict):
            said[field] = reference(value, field)
    if said.get("location", "header") != "header":
        raise ValueError("a key in the address would be in the logs of whoever passes it on: location is header")
    auth = cls(**said).resolve()
    if kind == "oauth2_client_credentials":
        auth.session = session_for(auth.access_token_url)
    session = session_for(client["base_url"])
    send = session.send

    def noted(request, **kwargs):            # what was made of the key is as good as the key: a token, or name and password together
        header = request.headers.get(auth.name if kind == "api_key" else "Authorization")
        if header:
            secrets.add(header.split(" ", 1)[-1])
        return send(request, **kwargs)
    session.send = noted
    return {**client, "auth": auth, "session": session}


def no_keys_here(source):
    if urlsplit(source["client"]["base_url"]).username:
        raise ValueError("no name or password in base_url: use source.client.auth")
    places = [source["client"], source.get("resource_defaults", {}), *source.get("resources", [])]
    for place in places:
        if not isinstance(place, dict):
            continue
        endpoint = place.get("endpoint") if isinstance(place.get("endpoint"), dict) else {}
        if "auth" in endpoint:
            raise ValueError("one sign-in for a service: source.client.auth")
        for named in (place.get("headers"), endpoint.get("headers"), endpoint.get("params"), endpoint.get("json")):
            for name in named or {}:
                if KEY_NAMES.search(name):
                    raise ValueError(f"{name}: a key is not written in the settings: use source.client.auth")


def scrub(text, secrets):
    for secret in sorted(secrets, key=len, reverse=True):
        text = text.replace(secret, "***")
    return text


def raw(row, path):
    for part in path.split("."):
        if isinstance(row, list) and part.isdigit():
            row = row[int(part)] if int(part) < len(row) else None
        else:
            row = row.get(part) if isinstance(row, dict) else None
    return row


def cell(row, path):
    row = raw(row, path)
    if row is None:
        return ""
    if isinstance(row, bool):
        return "yes" if row else "no"
    if isinstance(row, date):
        return row.strftime("%Y-%m-%d")
    # a day alone is what an expectation goes by
    day = re.fullmatch(r"(\d{4}-\d\d-\d\d)T\d\d:\d\d:\d\d\S*", row) if isinstance(row, str) else None
    return day[1] if day else re.sub(r"\s+", " ", str(row)).strip()


def lines_of(table, rows):
    known = {}
    for row in rows:
        if "without" in table and raw(row, table["without"]) is not None:
            continue
        line = [cell(row, path) for path in table["columns"].values()]
        known.setdefault(line[0], line)      # the first column says which it is
    return list(known.values())


def old_lines(path):
    with path.open(newline="", encoding="utf-8") as f:
        return list(csv.reader(f))[1:]


def write(path, header, lines, may_be_empty):
    if not lines and not may_be_empty and path.exists() and old_lines(path):
        raise RuntimeError(f"{path.name}: nothing came where there were rows")
    new = path.with_name(f".{path.name}")
    with new.open("w", newline="", encoding="utf-8") as f:
        csv.writer(f).writerows([header, *lines])
    if path.exists() and path.read_bytes() == new.read_bytes():
        new.unlink()                             # nothing new, so nobody has to read it again
    else:
        new.replace(path)


def plan(settings, folder):
    """Which resources are asked only for what is new, and from when. All is read the first time, every `full_every` times, and
    when the settings or the tables are not those of the last time: that is when rows that the service no longer has go."""
    source = settings["source"]
    new_only = {r["name"]: r["endpoint"]["incremental"] for r in source["resources"]
                if isinstance(r, dict) and isinstance(r.get("endpoint"), dict) and "incremental" in r["endpoint"]}
    if not new_only:
        return {}, None
    text = json.dumps(source)
    if "incremental" in source.get("resource_defaults", {}).get("endpoint", {}):
        raise ValueError("say incremental at each resource")
    if "{resources." in text or '"resolve"' in text:
        raise ValueError("a resource that asks about another's rows cannot go with only what is new")
    for name, said in new_only.items():
        if set(said) != {"cursor_path", "start_param"}:
            raise ValueError(f"{name}: incremental takes cursor_path and start_param")
    for name, table in settings["tables"].items():
        if len({n in new_only for n in table["from"]}) > 1:
            raise ValueError(f"{name}: all of its resources are asked for what is new, or none")
    every = settings.get("full_every", 24)
    state = {"for": hashlib.sha256(json.dumps([source, settings["tables"]], sort_keys=True).encode()).hexdigest(), "read": 0, "since": {}}
    try:
        last = json.loads((folder / ".since.json").read_text())
    except (FileNotFoundError, ValueError):
        return new_only, state
    whole = (last.get("for") != state["for"] or last["read"] + 1 >= every or set(new_only) - set(last["since"])
             or not all((folder / f"{name}.csv").exists() for name in settings["tables"]))
    if not whole:
        state.update(read=last["read"] + 1, since=last["since"])
    return new_only, state


def from_service(settings, folder, secrets):
    source = copy.deepcopy(settings["source"])
    # dlt guesses how pages follow each other when it is not told, and takes the first page for all when it cannot
    if "paginator" not in source.get("client", {}):
        raise ValueError("say how pages follow each other: source.client.paginator (single_page if there is one)")
    no_keys_here(source)
    new_only, state = plan(settings, folder)
    partial = set(state["since"]) if state else set()
    for resource in source["resources"]:
        if isinstance(resource, dict) and resource["name"] in new_only:
            said = resource["endpoint"].pop("incremental")
            if resource["name"] in partial:       # dlt asks with it, and drops what is older
                resource["endpoint"]["incremental"] = {**said, "initial_value": state["since"][resource["name"]]}
    if "auth" in source["client"]:
        source["client"] = signed_in(source["client"], secrets)
    else:
        source["client"]["session"] = session_for(source["client"]["base_url"], keyed=False)
    resources = {r.name: r for r in rest_api_resources(source)}

    read = {}
    for name in {n for table in settings["tables"].values() for n in table["from"]}:
        read[name] = list(resources[name])
        if name in new_only:
            moments = [str(m) for row in read[name] if (m := raw(row, new_only[name]["cursor_path"])) is not None]
            last = max(moments + ([state["since"][name]] if name in partial else []), default=None)
            if last is not None:
                state["since"][name] = last

    made = {}
    for name, table in settings["tables"].items():
        lines = lines_of(table, [row for n in table["from"] for row in read[n]])
        if partial.issuperset(table["from"]):     # what is new takes the place of what was, and the rest stays
            known = {line[0]: line for line in old_lines(folder / f"{name}.csv")}
            known.update((line[0], line) for line in lines)
            lines = list(known.values())
        made[name] = lines
    return made, state


def from_database(settings, secrets):
    """Chosen columns of chosen tables, read only. dlt reads them (sql_database), through SQLAlchemy."""
    from dlt.sources.sql_database import sql_table
    from sqlalchemy import create_engine
    from sqlalchemy.engine import make_url

    said = settings["database"]
    url = make_url(said["url"])
    if url.password or "password" in url.query:
        raise ValueError('no password in the url: database.password is {"file": PATH} or {"env": NAME}')
    if url.drivername == "sqlite":
        engine = create_engine(f"sqlite:///file:{url.database}?mode=ro&uri=true")
    elif url.drivername == "postgresql+pg8000":
        if "password" in said:
            secrets.add(reference(said["password"], "password"))
            url = url.set(password=reference(said["password"], "password"))
        over_tls = said.get("tls", True) and url.host not in ("127.0.0.1", "localhost", "::1")
        engine = create_engine(url, connect_args={"ssl_context": ssl.create_default_context()} if over_tls else {})
        engine = engine.execution_options(postgresql_readonly=True)
    else:
        raise ValueError("database.url begins with postgresql+pg8000:// or sqlite:///")
    made = {}
    try:
        for name, table in settings["tables"].items():
            columns, most = list(table["columns"].values()), table.get("limit", 10_000)
            found = list(sql_table(engine, table=table["table"], schema=table.get("schema"), included_columns=columns,
                                   reflection_level="minimal", query_adapter_callback=lambda query, *_, most=most: query.limit(most + 1)))
            if len(found) > most:            # a part would be taken for all
                raise RuntimeError(f"{name}: more than {most} rows (tables.{name}.limit)")
            if found and (missing := [c for c in columns if c not in found[0]]):
                raise ValueError(f"{name}: no such column: {', '.join(missing)}")
            made[name] = sorted(lines_of({"columns": table["columns"]}, found))   # a database gives them in any order
    finally:
        engine.dispose()
    return made


def once(settings, folder, secrets=None):
    secrets = set() if secrets is None else secrets
    for name in settings["tables"]:
        if not re.fullmatch(r"\w[\w -]*", name):
            raise ValueError(f"not a name for a table: {name}")
    if "database" in settings:
        made, state = from_database(settings, secrets), None
    else:
        made, state = from_service(settings, folder, secrets)
    # a service that says back what it was sent must not get it into a table
    text = json.dumps([made, state], ensure_ascii=False)
    if any(secret in text for secret in secrets):
        raise RuntimeError("the key came back in what was read: nothing is written")
    for name, lines in made.items():             # all or none: tables refer to each other
        table = settings["tables"][name]
        write(folder / f"{name}.csv", list(table["columns"]), lines, table.get("may_be_empty", False))
    if state:
        (folder / ".since.json").write_text(json.dumps(state) + "\n")
    (folder / ".connected").write_text(datetime.now(timezone.utc).isoformat(timespec="seconds") + "\n")
    return {name: len(lines) for name, lines in made.items()}


def main(args):
    folder, seconds = Path(args[1]), int(args[2]) if len(args) > 2 else None
    while True:
        secrets = set()
        try:
            print(json.dumps(once(json.loads(Path(args[0]).read_text()), folder, secrets)), flush=True)
        except Exception as e:                   # noqa: BLE001  a service has many ways to fail, and the next time may be good
            # scrubbed before it is cut, so that no part of a key is left at the end
            print(f"not read: {type(e).__name__}: {scrub(str(e), secrets)[:400]}", file=sys.stderr, flush=True)
            if seconds is None:
                return 1
        if seconds is None:
            return 0
        time.sleep(seconds)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
