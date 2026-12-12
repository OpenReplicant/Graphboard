"""The dashboard: a list of client folders, one page each, and their boards. Listens on 127.0.0.1 only."""

import html
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, quote, unquote, urlsplit

import yaml

import approval
import chat
import cms
import enginewire
import graphboard
import ledger
from board import Board

STAGES = ["prospect", "consultation booked", "consulted", "proposal sent", "client", "not now"]
CSS = """<style>
:root{--bg:#f5f6f8;--card:#fff;--ink:#171a21;--dim:#6a7080;--line:#e3e5ea;--acc:#4f5bd5}
@media(prefers-color-scheme:dark){:root{--bg:#111318;--card:#1b1e26;--ink:#e9eaee;--dim:#99a0b0;--line:#2c303b;--acc:#8b95ff}}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 Inter,system-ui,sans-serif}
main{max-width:1000px;margin:0 auto;padding:28px 20px 60px}a{color:var(--acc);text-decoration:none}
h1{margin:4px 0 18px}h2{font-size:16px;margin:0 0 10px}.dim{color:var(--dim)}
.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:18px;margin-bottom:16px}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(230px,1fr));gap:14px}
.grid .card{margin:0;display:block;color:inherit}.pill{display:inline-block;border:1px solid var(--line);border-radius:99px;padding:1px 10px;font-size:12px}
input,select,textarea{font:inherit;color:inherit;background:var(--bg);border:1px solid var(--line);border-radius:8px;padding:8px 10px;box-sizing:border-box}
textarea{width:100%;min-height:340px;font-family:ui-monospace,monospace;font-size:13px}label{display:block;margin-bottom:10px}label input,label select{width:100%}
button,.btn{font:inherit;background:var(--acc);color:#fff;border:0;border-radius:8px;padding:9px 16px;cursor:pointer;display:inline-block}
pre{white-space:pre-wrap;overflow-wrap:anywhere}li{margin:2px 0}
</style>"""
e = html.escape


def info_of(folder):
    try:
        info = yaml.safe_load((folder / "client.yaml").read_text())
        return info if isinstance(info, dict) else {}
    except (OSError, yaml.YAMLError):
        return {}


def page(title, body):
    return f"<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width'><title>{e(title)}</title>{CSS}<main>{body}</main>"


def home(root):
    cards = []
    for folder in sorted(p for p in root.iterdir() if (p / "client.yaml").is_file()):
        i = info_of(folder)
        cards.append(f"<a class=card href='/c/{quote(folder.name)}'><h2>{e(str(i.get('name') or folder.name))}</h2>"
                     f"<span class=pill>{e(str(i.get('stage') or i.get('pack') or ''))}</span>"
                     f"<div class=dim>{e(str(i.get('next_step') or ('no next step' if 'stage' in i else '')))}</div></a>")
    return page("graphboard", f"<h1>Boards</h1><div class=card><form method=post action=/new><input type=hidden name=pack value=general>"
                f"<input name=name placeholder='A name (optional)' size=30> <button>Start a new board</button> "
                f"<span class=dim>a blank graph and an empty chat</span></form></div><div class=card>"
                f"<details><summary>Add a business prospect</summary><form method=post action=/new>"
                f"<input name=name placeholder='Business name' required size=30> "
                f"<input name=website placeholder='Their website (optional)' size=30> <button>Add prospect</button></form></details>"
                f"<div class=dim>Folders in {e(str(root))}</div></div>"
                f"<div class=grid>{''.join(cards) or '<div class=dim>No one yet.</div>'}</div>")


def review(folder, message=""):
    """What waits for approval, what was decided lately, and the setting."""
    base, name = f"/c/{quote(folder.name)}", str(info_of(folder).get("name") or folder.name)
    button = lambda do, which, label: (f"<form method=post action='{base}/review' style='display:inline'>"
                                       f"<input type=hidden name=do value={do}><input type=hidden name=id value={which}><button>{label}</button></form> ")
    current = Board(folder).mode()
    modes = "".join(button("mode", m, f"{'● ' if m == current else ''}{label}")
                    for m, label in zip(approval.MODES, ("Review all", "Auto-add", "Auto")))
    waiting = "".join(
        f"<div class=card><div class=dim>{e(w.get('why') or approval.WHY[w['kind']])}</div><b>{e(approval.describe(w['change']))}</b>"
        f"<pre>{e(chr(10).join(graphboard.many(w['change'].get('evidence')) + graphboard.many(w['change'].get('add_evidence'))))}</pre>"
        f"{button('approve', w['id'], 'Approve')}{button('reject', w['id'], 'Reject')}"
        f"{button('same', w['id'], e('It is ' + w['same']['item'])) if w.get('same') else ''}</div>" for w in Board(folder).waiting())
    recent = "".join(f"<li><span class=dim>{e(str(r['at']))} · {e(ledger.kind(r))} · "
                     f"{e(str(r['agent']))}</span> {e(ledger.summary(r))}</li>"
                     for r in reversed(Board(folder).log(25)))
    return page(f"Review · {name}", f"<a href='{base}'>← {e(name)}</a><h1>Review</h1><div class=card>Approve: {modes}"
                f"<div class=dim>Auto-add saves sourced additions. Auto saves everything that passes the checks, before you see it.</div></div>"
                + (f"<p><b>{e(message)}</b></p>" if message else "")
                + (waiting and f"<p>{button('approve', 'all', 'Approve all')}{button('reject', 'all', 'Reject all')}</p>{waiting}"
                   or "<p class=dim>Nothing waiting.</p>")
                + f"<div class=card><h2>Recent</h2>{button('undo', 'last', 'Undo the last save')}<ul>{recent or '<li class=dim>nothing yet</li>'}</ul></div>")


def client(folder):
    i, data, base = info_of(folder), Board(folder).items(), f"/c/{quote(folder.name)}"
    notes = folder / "notes" / "consultation.md"
    field = lambda k, label: f"<label>{label}<input name={k} value='{e(str(i.get(k) or ''), quote=True)}'></label>"
    options = "".join(f"<option{' selected' if s == i.get('stage') else ''}>{s}</option>" for s in STAGES)
    if data["items"]:
        measures = "".join(
            f"<li><b>{e(m['title'])}:</b> {e(m.get('value') or '?')}"
            f"{' <span class=dim>(target ' + e(m['target']) + ')</span>' if m.get('target') else ''}</li>"
            for m in data["numbers"])
        found = (f"<p><a class=btn href='{base}/chat'>Chat and board</a> <a class=btn href='{base}/map'>Open the board</a></p>"
                 f"<h2>Numbers</h2><ul>{measures or '<li class=dim>none yet</li>'}</ul>"
                 f"<h2>Ask the client</h2><ul>{''.join(f'<li>{e(q[1])}</li>' for q in data['questions']) or '<li class=dim>nothing yet</li>'}</ul>"
                 f"<h2>Gaps in the board</h2><ul>{''.join(f'<li>{e(g[1])}</li>' for g in data['gaps']) or '<li class=dim>none</li>'}</ul>")
    else:
        start = "Research them from public sources" if graphboard.web_allowed(folder) else "Start mapping"
        found = (f"<p><a class=btn href='{base}/chat'>{start}</a></p>"
                 f"<p class=dim>No board yet. Put their files in <code>{e(str(folder / 'material'))}</code>, then give the "
                 f"chat anything: a file, notes you paste, what you were told. It proposes each change with its quote "
                 f"and saves when you agree. (Or open Claude Code in the folder: it works the same.)</p>")
    if (folder / "opening-note.md").is_file():
        found = (f"<p><a class=btn href='{base}/file/opening-note.md'>Opening note</a> "
                 f"<span class=dim>for the prospect: read it before you send it</span></p>") + found
    ifs = graphboard.what_ifs(folder)
    if ifs:
        found += "<h2>What if</h2><ul>" + "".join(
            f"<li><a href='{base}/file/{quote(w['path'])}'>{e(w['question'])}</a><br>{e(w['answer'])}</li>" for w in ifs) + "</ul>"
    if data["problems"]:
        found += f"<h2>Board problems</h2><ul>{''.join(f'<li>{e(x)}</li>' for x in data['problems'])}</ul>"
    files = "".join(
        f"<li><a href='{base}/file/{quote(str(p.relative_to(folder)))}'>{e(str(p.relative_to(folder)))}</a></li>"
        for p in sorted(folder.rglob("*")) if p.is_file() and not any(x.startswith(".") for x in p.relative_to(folder).parts))
    site = str(i.get("website") or "")
    link = (f"<p><a href='{e(site, quote=True)}' rel=noreferrer target=_blank>{e(site)}</a></p>"
            if site.startswith(("http://", "https://")) else "")
    link += f"<p><a href='{base}/cms'>Open the content view</a></p>"
    return page(str(i.get("name") or folder.name), f"<a href=/>← Boards</a><h1>{e(str(i.get('name') or folder.name))}</h1>{link}"
                f"<div class=card><form method=post action='{base}/info'><label>Stage<select name=stage>{options}</select></label>"
                f"{field('contact', 'Contact')}{field('next_step', 'Next step')}<button>Save</button></form></div>"
                f"<div class=card><h2>Findings</h2>{found}</div>"
                f"<div class=card><h2>Consultation notes</h2><form method=post action='{base}/notes'>"
                f"<textarea name=notes>\n{e(notes.read_text(errors='replace') if notes.is_file() else '')}</textarea><button>Save notes</button></form></div>"
                f"<div class=card><h2>Files</h2><ul>{files}</ul></div>")


def content(folder):
    """The content screen: items, sources, review and chat for one board, and what its modules add."""
    name = str(info_of(folder).get("name") or folder.name)
    return ((graphboard.HERE / "cms.html").read_text().replace("__TITLE__", e(name))
            .replace("__BASE__", json.dumps(f"/c/{quote(folder.name)}").replace("<", "\\u003c")))


class Handler(BaseHTTPRequestHandler):
    root: Path

    def log_message(self, *args):
        pass

    def local(self):
        """Refuse other host names (DNS rebinding) and other sites' forms."""
        port = self.server.server_address[1]
        hosts = {f"127.0.0.1:{port}", f"localhost:{port}"}
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in hosts and (origin is None or urlsplit(origin).netloc in hosts)

    def send(self, body, status=200, kind="text/html"):
        raw = body.encode()
        self.send_response(status)
        self.send_header("Content-Type", f"{kind}; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(raw)

    def events(self, folder):
        """Server-sent events: 'map' with the folder's stamp whenever it changes; a comment now and then otherwise."""
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        last, quiet = None, 0
        try:
            while True:
                now = Board(folder).stamp()
                if now != last or quiet >= 15:
                    self.wfile.write(f"event: map\ndata: {now}\n\n".encode() if now != last else b": still here\n\n")
                    self.wfile.flush()
                    last, quiet = now, 0
                time.sleep(1)
                quiet += 1
        except (BrokenPipeError, ConnectionResetError):
            return

    def chat(self, name, action, length):
        """The chat's actions. They start programs on this computer, so they need a header no other site can send."""
        folder = self.folder(name)
        if self.headers.get("X-Graphboard") != "1" or not folder:
            return self.send("refused", 403, "text/plain")
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
            talk = chat.chat_for(folder)
            if action == "send":
                talk.send(str(body.get("message", "")), str(body.get("model", "haiku")))
            elif action == "stop":
                talk.stop()
            elif action == "new":
                talk.restart()
            else:
                return self.send("not found", 404, "text/plain")
        except (ValueError, json.JSONDecodeError) as error:
            return self.send(str(error), 400, "text/plain")
        self.send("ok", kind="text/plain")

    def act(self, name, length):
        """What the content screen's controls do. Like the chat, they need a header no other site can send."""
        folder = self.folder(name)
        if self.headers.get("X-Graphboard") != "1" or not folder:
            return self.send("refused", 403, "text/plain")
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
            if not isinstance(body, dict):
                raise ValueError("not a request")
            self.send(str(cms.act(folder, body)), kind="text/plain")
        except (ValueError, OSError) as error:
            self.send(str(error), 400, "text/plain")

    def go(self, to):
        self.send_response(303)
        self.send_header("Location", to)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def folder(self, name):
        path = (self.root / name).resolve()
        return path if path.parent == self.root and (path / "client.yaml").is_file() else None

    def do_GET(self):
        if not self.local():
            return self.send("refused", 403, "text/plain")
        parts = [unquote(p) for p in urlsplit(self.path).path.split("/") if p]
        if not parts:
            return self.send(home(self.root))
        folder = self.folder(parts[1]) if len(parts) > 1 and parts[0] == "c" else None
        if folder:
            if len(parts) == 2:
                business = info_of(folder).get("pack") in (None, "business")
                return self.send(client(folder) if business else content(folder))
            if parts[2:] == ["cms"]:
                return self.send(content(folder))
            if parts[2:] == ["cms.json"]:
                return self.send(json.dumps(cms.data(folder), default=str), kind="application/json")
            if len(parts) == 4 and parts[2] == "module":     # a module's part of the content screen
                module = parts[3].removesuffix(".js")
                script = graphboard.PACKS / module / "cms.js"
                if module in graphboard.modules_in(graphboard.PACKS) and script.is_file():
                    return self.send(script.read_text(), kind="text/javascript")
            if parts[2:] == ["impact"]:
                wanted = parse_qs(urlsplit(self.path).query).get("id", [""])[0]
                try:
                    return self.send(json.dumps(cms.about(folder, wanted)), kind="application/json")
                except ValueError as error:
                    return self.send(str(error), 404, "text/plain")
            if parts[2:] == ["map"]:
                base = f"/c/{quote(folder.name)}"
                live = {"json": f"{base}/map.json", "events": f"{base}/events", "stamp": Board(folder).stamp()}
                return self.send(graphboard.render({**Board(folder).items(), "live": live}))
            if parts[2:] == ["review"]:
                return self.send(review(folder))
            if parts[2:] == ["chat"]:
                base = f"/c/{quote(folder.name)}"
                name = str(info_of(folder).get("name") or folder.name)
                hint = ("Give it anything: a file in material/, pasted notes, what you were told."
                        if graphboard.pack_of(folder)["name"] == "business" else
                        "What would you like to map? Talk, paste, ask, or name a file in material/.")
                link = ("" if graphboard.pack_of(folder)["name"] == "business" else
                        f"<a href='{base}/review' target=_blank style='margin:0'>Review</a>")
                return self.send(chat.PAGE.replace("__REVIEW__", link).replace("__HINT__", hint).replace("__TITLE__", e(name)).replace("__MAP__", f"{base}/map")
                                 .replace("__BACK__", base).replace("__BASE__", json.dumps(f"{base}/chat")))
            if parts[2:] == ["chat", "log"]:
                after = parse_qs(urlsplit(self.path).query).get("after", ["0"])[0]
                talk = chat.chat_for(folder)
                entries, total = talk.since(int(after) if after.isdigit() else 0)
                return self.send(json.dumps({"entries": entries, "total": total, "busy": talk.busy,
                                             "web": graphboard.web_allowed(folder)}), kind="application/json")
            if len(parts) == 4 and parts[2] == "window":     # one agent's window: ?message=...
                import window
                said = parse_qs(urlsplit(self.path).query).get("message", [""])[0]
                return self.send(json.dumps(window.window(folder, parts[3], said), ensure_ascii=False), kind="application/json")
            if parts[2:] == ["ledger"]:            # the board's ledger, read only: ?since=N, ?see=1, ?limit=N
                asked = parse_qs(urlsplit(self.path).query)
                since, limit = asked.get("since", [""])[0], asked.get("limit", ["500"])[0]
                try:
                    rows = ledger.lines(folder, int(since) if since.isdigit() else None, asked.get("see", [""])[0] == "1")
                    ok, problems = ledger.verify(folder)
                except (ValueError, OSError) as error:
                    return self.send(str(error), 400, "text/plain")
                rows = rows[-max(1, int(limit)):] if limit.isdigit() else rows
                return self.send(json.dumps({"lines": [ledger.shown(r) for r in rows], "ok": ok, "problems": problems},
                                            ensure_ascii=False), kind="application/json")
            if parts[2:] == ["map.json"]:
                return self.send(json.dumps(Board(folder).items()), kind="application/json")
            if parts[2:] == ["events"]:
                return self.events(folder)
            if parts[2] == "file":
                path = folder.joinpath(*parts[3:]).resolve()
                if path.is_relative_to(folder) and path.is_file():
                    return self.send(path.read_text(errors="replace"), kind="text/plain")
        self.send("not found", 404, "text/plain")

    def do_POST(self):
        if not self.local():
            return self.send("refused", 403, "text/plain")
        length = int(self.headers.get("Content-Length") or 0)
        if length > 1_000_000:
            return self.send("too large", 413, "text/plain")
        parts = [unquote(p) for p in urlsplit(self.path).path.split("/") if p]
        if len(parts) == 3 and parts[0] == "c" and parts[2] == "act":
            return self.act(parts[1], length)
        if len(parts) == 4 and parts[0] == "c" and parts[2:] == ["v1", "systemone"]:     # the decision wire; reads only
            folder = self.folder(parts[1])
            if not folder:
                return self.send("not found", 404, "text/plain")
            try:
                found = Board(folder).answer(json.loads(self.rfile.read(length) or b"{}"))
            except (ValueError, OSError) as error:
                return self.send(str(error), 400, "text/plain")
            return self.send(json.dumps(found), kind="application/json")
        if len(parts) == 4 and parts[0] == "engine" and parts[2] == "v1":       # the engine's operations (enginewire.py)
            try:
                return self.send(json.dumps(enginewire.serve_op(self.root, parts[1], parts[3], self.rfile.read(length))),
                                 kind="application/json")
            except (ValueError, OSError) as error:
                return self.send(str(error), 400, "text/plain")
        if len(parts) == 5 and parts[0] == "c" and parts[2:4] == ["v1", "env"] and parts[4] in ("observe", "execute"):
            import boardenv                     # the board as an environment; the actor is fixed until keys exist
            folder = self.folder(parts[1])
            if not folder:
                return self.send("not found", 404, "text/plain")
            try:
                body = json.loads(self.rfile.read(length) or b"{}")
                out = (boardenv.observe(folder, "agent", str(body.get("message", ""))) if parts[4] == "observe"
                       else boardenv.execute(folder, "agent", str(body.get("action", "")), body.get("params") or {}))
            except (ValueError, OSError) as error:
                return self.send(str(error), 400, "text/plain")
            return self.send(json.dumps(out, ensure_ascii=False), kind="application/json")
        if len(parts) == 4 and parts[0] == "c" and parts[2] == "chat":
            return self.chat(parts[1], parts[3], length)
        form = {k: v[0] for k, v in parse_qs(self.rfile.read(length).decode(), keep_blank_values=True).items()}
        parts = [unquote(p) for p in urlsplit(self.path).path.split("/") if p]
        if parts == ["new"]:
            try:
                if form.get("pack") == graphboard.GENERAL:
                    name = form.get("name", "").strip() or f"Board {time.strftime('%Y-%m-%d %H%M%S')}"
                    graphboard.shared_catalog(self.root)
                    folder = graphboard.new_client(self.root, name, pack=graphboard.GENERAL)
                    return self.go(f"/c/{quote(folder.name)}")
                folder = graphboard.new_client(self.root, form.get("name", ""), website=form.get("website", ""))
                return self.go(f"/c/{quote(folder.name)}")
            except FileExistsError:
                return self.go(f"/c/{quote(graphboard.slugify(form.get('name', '')))}")
            except ValueError as error:
                return self.send(str(error), 400, "text/plain")
        folder = self.folder(parts[1]) if len(parts) == 3 and parts[0] == "c" else None
        if folder and parts[2] == "review":
            do, which, message = form.get("do"), form.get("id", ""), ""
            try:
                if do in ("approve", "reject"):
                    Board(folder).decide(do, which, "dashboard")
                elif do == "same":
                    message = Board(folder).decide("same", which, "dashboard")
                elif do == "undo":
                    Board(folder).decide("undo")
                elif do == "mode" and which in approval.MODES:
                    info = info_of(folder)
                    info["approve"] = which
                    (folder / "client.yaml").write_text(yaml.safe_dump(info, sort_keys=False, allow_unicode=True))
            except (ValueError, OSError) as error:
                message = str(error)
            return self.send(review(folder, message))
        if folder and parts[2] == "info":
            info = info_of(folder)
            info.update({k: form[k] for k in ("stage", "contact", "next_step") if k in form})
            if form.get("web") in ("automatic", "on", "off"):
                info.pop("web", None)
                if form["web"] != "automatic":
                    info["web"] = form["web"] == "on"
            (folder / "client.yaml").write_text(yaml.safe_dump(info, sort_keys=False, allow_unicode=True))
        elif folder and parts[2] == "notes":
            (folder / "notes").mkdir(exist_ok=True)
            (folder / "notes" / "consultation.md").write_text(form.get("notes", "").replace("\r\n", "\n"))
        else:
            return self.send("not found", 404, "text/plain")
        self.go(f"/c/{quote(folder.name)}")


def server(root, port):
    root = Path(root).expanduser()
    root.mkdir(parents=True, exist_ok=True)
    handler = type("H", (Handler,), {"root": root.resolve()})
    return ThreadingHTTPServer(("127.0.0.1", port), handler)


def serve(root, port):
    httpd = server(root, port)
    print(f"Dashboard: http://127.0.0.1:{port}/   (clients in {httpd.RequestHandlerClass.root})   Ctrl+C stops it")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0
