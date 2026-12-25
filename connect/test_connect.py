"""python -m unittest, in the image; the service is a small one on this machine."""
import base64
import csv
import json
import os
import socket
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from urllib.parse import parse_qs, urlsplit
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import connect

PAGES = {}
ASKED = []      # (port, method, path, headers, body) of every request
KEY = "made-up-key-4f2a9c81"
HERE = Path(__file__).parent


class Service(BaseHTTPRequestHandler):
    def answer(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
        ASKED.append((self.server.server_port, self.command, self.path, dict(self.headers), body))
        # a page of the list by its number, or the path alone
        page = PAGES.get(self.path) or PAGES.get(self.path.split("&")[0]) or PAGES.get(self.path.split("?")[0])
        if callable(page):
            page = page(self, body)
        code, said, following = page or (404, {}, None)
        self.send_response(code, said.pop("reason", None) if isinstance(said, dict) else None)
        self.send_header("Content-Type", "application/json")
        if code in (301, 302, 307):
            self.send_header("Location", following)
        elif following:
            self.send_header("Link", f'<http://127.0.0.1:{self.server.server_port}{following}>; rel="next"')
        self.end_headers()
        self.wfile.write(json.dumps(said).encode())

    do_GET = do_POST = answer

    def log_message(self, *_):
        pass


def serve(test):
    server = HTTPServer(("127.0.0.1", 0), Service)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    test.addCleanup(server.server_close)
    test.addCleanup(server.shutdown)
    return server


def order(n, **more):
    return {"id": f"O-{n}", "customer": {"name": "Bell  Joinery\nLtd"}, "at": f"2026-12-0{n}T10:00:00Z", "paid": None, "open": True, **more}


class Base(unittest.TestCase):
    def setUp(self):
        self.server = serve(self)
        self.url = f"http://127.0.0.1:{self.server.server_port}/"
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        keys = tempfile.TemporaryDirectory()
        self.addCleanup(keys.cleanup)
        self.keys = Path(keys.name)
        (self.keys / "key").write_text(KEY + "\n")
        self.key = {"file": str(self.keys / "key")}
        PAGES.clear()
        ASKED.clear()

    def table(self, name="orders"):
        with (self.folder / f"{name}.csv").open() as f:
            return list(csv.DictReader(f))

    def run_it(self, settings):
        """The program as it is run, with all that it prints"""
        f = self.keys / "settings.json"
        f.write_text(json.dumps(settings))
        done = subprocess.run([sys.executable, str(HERE / "connect.py"), str(f), str(self.folder)], capture_output=True, text=True, timeout=60)
        return done.returncode, done.stdout + done.stderr

    def kept(self):
        return "".join(f.read_text() for f in self.folder.iterdir())


class Connect(Base):
    def setUp(self):
        super().setUp()
        PAGES["/orders"] = (200, [order(1), order(2)], "/orders?page=2")
        PAGES["/orders?page=2"] = (200, [order(3, paid="2026-12-09T08:00:00+01:00"), order(1)], None)
        self.settings = {
            "source": {"client": {"base_url": f"http://127.0.0.1:{self.server.server_port}/", "paginator": "header_link"}, "resources": ["orders"]},
            "tables": {"orders": {"from": ["orders"], "columns": {"Order No": "id", "Customer": "customer.name", "Placed": "at", "Paid": "paid", "Open": "open"}}},
        }

    def test_all_pages_each_row_once_with_days_and_words(self):
        self.assertEqual(connect.once(self.settings, self.folder), {"orders": 3})
        first, _, third = self.table()
        self.assertEqual(first, {"Order No": "O-1", "Customer": "Bell Joinery Ltd", "Placed": "2026-12-01", "Paid": "", "Open": "yes"})
        self.assertEqual(third["Paid"], "2026-12-09")

    def test_what_is_the_same_is_not_written_again(self):
        connect.once(self.settings, self.folder)
        before = (self.folder / "orders.csv").stat()
        connect.once(self.settings, self.folder)
        after = (self.folder / "orders.csv").stat()
        self.assertEqual((before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns))
        self.assertEqual({f.name for f in self.folder.iterdir()}, {"orders.csv", ".connected"})

    def test_a_service_that_fails_or_forgets_leaves_what_was_there(self):
        connect.once(self.settings, self.folder)
        PAGES["/orders?page=2"] = (404, {}, None)
        with self.assertRaises(Exception):
            connect.once(self.settings, self.folder)
        PAGES["/orders"] = (200, [], None)
        with self.assertRaisesRegex(RuntimeError, "nothing came"):
            connect.once(self.settings, self.folder)
        self.assertEqual(len(self.table()), 3)
        self.settings["tables"]["orders"]["may_be_empty"] = True
        self.assertEqual(connect.once(self.settings, self.folder), {"orders": 0})

    def test_a_table_that_was_empty_may_stay_so(self):
        PAGES["/orders"] = (200, [], None)
        self.assertEqual(connect.once(self.settings, self.folder), {"orders": 0})
        self.assertEqual(connect.once(self.settings, self.folder), {"orders": 0})

    def test_pages_are_not_guessed_and_names_stay_in_the_folder(self):
        del self.settings["source"]["client"]["paginator"]
        with self.assertRaisesRegex(ValueError, "paginator"):
            connect.once(self.settings, self.folder)
        self.settings["source"]["client"]["paginator"] = "header_link"
        self.settings["tables"] = {"../x": self.settings["tables"]["orders"]}
        with self.assertRaisesRegex(ValueError, "not a name"):
            connect.once(self.settings, self.folder)

    def test_without_a_key_too_no_other_address_is_asked(self):
        other = serve(self)                         # stands for what only this machine or its network reaches
        there = f"http://127.0.0.1:{other.server_port}/inner"
        for name, pages in (("a redirect", {"/orders": (302, {}, there)}),
                            ("a next page", {"/orders": (200, [order(1)], "/more"), "/more": (302, {}, there)})):
            with self.subTest(name):
                ASKED.clear()
                PAGES.clear()
                PAGES.update(pages)
                code, out = self.run_it(self.settings)
                self.assertEqual(code, 1)
                self.assertIn("not followed:", out)
                self.assertEqual([a for a in ASKED if a[0] == other.server_port], [])
                self.assertFalse((self.folder / "orders.csv").exists())

    def test_outside_the_image_too_orjson_is_not_loaded(self):
        env = {k: v for k, v in os.environ.items() if k != "DLT_USE_JSON"}
        ask = "import sys, connect; from dlt.common.json import json; print(json._impl_name, 'orjson' in sys.modules)"
        done = subprocess.run([sys.executable, "-c", ask], cwd=Path(connect.__file__).parent, env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(done.stdout.split(), ["simplejson", "False"], done.stderr)

    def test_nobody_else_is_asked(self):
        asked, real = set(), socket.getaddrinfo

        def seen(host, *a, **k):
            asked.add(host)
            return real(host, *a, **k)
        socket.getaddrinfo = seen
        try:
            f = self.folder / "s.json"
            f.write_text(json.dumps(self.settings))
            self.assertEqual(connect.main([str(f), str(self.folder)]), 0)
        finally:
            socket.getaddrinfo = real
        self.assertEqual(asked, {"127.0.0.1"})


class SignIn(Base):
    def setUp(self):
        super().setUp()
        PAGES["/orders"] = (200, [{"id": "O-1"}], None)
        self.settings = {"source": {"client": {"base_url": self.url, "paginator": "single_page"}, "resources": ["orders"]},
                         "tables": {"orders": {"from": ["orders"], "columns": {"Order No": "id", "Note": "note"}}}}

    def auth(self, **auth):
        self.settings["source"]["client"]["auth"] = auth

    def sent(self, header="Authorization"):
        return ASKED[-1][3].get(header)

    def test_each_kind_sends_what_it_should(self):
        self.auth(type="bearer", token=self.key)
        connect.once(self.settings, self.folder)
        self.assertEqual(self.sent(), f"Bearer {KEY}")
        os.environ["MADE_UP_KEY"] = KEY
        self.addCleanup(os.environ.pop, "MADE_UP_KEY")
        self.auth(type="api_key", name="X-API-Key", api_key={"env": "MADE_UP_KEY"})
        connect.once(self.settings, self.folder)
        self.assertEqual(self.sent("X-API-Key"), KEY)
        self.auth(type="http_basic", username="ann@example.com", password=self.key)
        connect.once(self.settings, self.folder)
        self.assertEqual(self.sent(), "Basic " + base64.b64encode(f"ann@example.com:{KEY}".encode()).decode())

    def test_oauth2_client_credentials(self):
        PAGES["/token"] = lambda h, body: (200, {"access_token": "made-up-token-77aa", "expires_in": 600}, None)
        self.auth(type="oauth2_client_credentials", access_token_url=self.url + "token", client_id="shop", client_secret=self.key,
                  access_token_request_data={"scope": "read"})
        connect.once(self.settings, self.folder)
        token, asked = ASKED
        self.assertEqual(parse_qs(token[4]), {"client_id": ["shop"], "client_secret": [KEY], "grant_type": ["client_credentials"], "scope": ["read"]})
        self.assertEqual(asked[3]["Authorization"], "Bearer made-up-token-77aa")

    def test_a_key_is_not_written_in_the_settings(self):
        for client in ({"auth": {"type": "bearer", "token": KEY}},
                       {"auth": {"type": "api_key", "api_key": self.key, "location": "query"}},
                       {"headers": {"Authorization": f"Bearer {KEY}"}},
                       {"headers": {"PRIVATE-TOKEN": KEY}}):
            with self.subTest(client):
                settings = json.loads(json.dumps(self.settings))
                settings["source"]["client"].update(client)
                code, out = self.run_it(settings)
                self.assertEqual(code, 1)
                self.assertNotIn(KEY, out)
        self.settings["source"]["client"] = {"base_url": "http://service.example/", "paginator": "single_page",
                                             "auth": {"type": "bearer", "token": self.key}}
        self.assertIn("https only", self.run_it(self.settings)[1])
        self.assertEqual(ASKED, [])

    def test_a_key_that_cannot_be_used_is_not_repeated(self):
        for held in (b"", b"made-up\nsecond-line", b"made-up-\xff\xfe"):
            (self.keys / "key").write_bytes(held)
            self.auth(type="bearer", token=self.key)
            code, out = self.run_it(self.settings)
            self.assertEqual(code, 1)
            self.assertNotIn("made-up", out)

    def test_a_service_that_says_the_key_back_when_it_fails(self):
        token = "made-up-token-77aa"

        def echo(handler, body):
            sent = handler.headers.get("Authorization") or handler.headers.get("X-API-Key")
            return 401, {"reason": f"no such key {sent}", "you_sent": sent, "body": body}, None
        PAGES["/orders"] = echo
        basic = base64.b64encode(f"ann:{KEY}".encode()).decode()
        for auth, never in (({"type": "bearer", "token": self.key}, [KEY]),
                            ({"type": "api_key", "name": "X-API-Key", "api_key": self.key}, [KEY]),
                            ({"type": "http_basic", "username": "ann", "password": self.key}, [KEY, basic]),
                            ({"type": "oauth2_client_credentials", "access_token_url": self.url + "token", "client_id": "shop",
                              "client_secret": self.key}, [KEY, token])):
            with self.subTest(auth["type"]):
                PAGES["/token"] = (200, {"access_token": token}, None)
                self.settings["source"]["client"]["auth"] = auth
                code, out = self.run_it(self.settings)
                self.assertEqual(code, 1)
                self.assertIn("401", out)
                for secret in never:
                    self.assertNotIn(secret, out + self.kept())
        PAGES["/token"] = echo
        code, out = self.run_it(self.settings)
        self.assertEqual(code, 1)
        self.assertNotIn(KEY, out)

    def test_a_service_that_says_the_key_back_in_a_row(self):
        PAGES["/orders"] = lambda h, body: (200, [{"id": "O-1", "note": h.headers["Authorization"]}], None)
        self.auth(type="bearer", token=self.key)
        code, out = self.run_it(self.settings)
        self.assertEqual(code, 1)
        self.assertIn("came back", out)
        self.assertNotIn(KEY, out)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_the_key_goes_to_no_other_address(self):
        other = serve(self)
        there = f"http://127.0.0.1:{other.server_port}/elsewhere"
        for auth in ({"type": "bearer", "token": self.key}, {"type": "api_key", "name": "X-API-Key", "api_key": self.key}):
            self.settings["source"]["client"]["auth"] = auth
            for name, pages, paginator in (("a redirect", {"/orders": (302, {}, there)}, "single_page"),
                                           ("a redirect of a next page", {"/orders": (200, [{"id": "O-1"}], "/more"), "/more": (302, {}, there)}, "header_link")):
                with self.subTest(f"{auth['type']}, {name}"):
                    ASKED.clear()
                    PAGES.clear()
                    PAGES.update(pages)
                    self.settings["source"]["client"]["paginator"] = paginator
                    code, out = self.run_it(self.settings)
                    self.assertEqual(code, 1)
                    self.assertIn("is not the address that the key is for", out)
                    self.assertEqual([a for a in ASKED if a[0] == other.server_port], [])
            # a next page that is named at another address
            ASKED.clear()
            PAGES["/orders"] = lambda h, b: (200, [{"id": "O-1"}], None)
            self.settings["source"]["client"]["paginator"] = {"type": "json_link", "next_url_path": "next"}
            PAGES["/orders"] = (200, {"next": there, "items": [{"id": "O-1"}]}, None)
            code, out = self.run_it(self.settings)
            self.assertIn("is not the address that the key is for", out)
            self.assertEqual([a for a in ASKED if a[0] == other.server_port], [])
        # nor does the secret of a sign-in, which a 307 would send again
        PAGES["/token"] = (307, {}, there)
        self.auth(type="oauth2_client_credentials", access_token_url=self.url + "token", client_id="shop", client_secret=self.key)
        ASKED.clear()
        self.assertEqual(self.run_it(self.settings)[0], 1)
        self.assertEqual([a[2] for a in ASKED], ["/token"])

    def test_a_redirect_at_the_same_address_is_followed(self):
        PAGES["/orders"] = (302, {}, self.url + "moved")
        PAGES["/moved"] = (200, [{"id": "O-9"}], None)
        self.auth(type="api_key", name="X-API-Key", api_key=self.key)
        self.assertEqual(connect.once(self.settings, self.folder), {"orders": 1})


class OnlyWhatIsNew(Base):
    def setUp(self):
        super().setUp()
        self.orders = {1: "2026-12-01T10:00:00Z", 2: "2026-12-02T10:00:00Z"}

        def page(handler, body):
            since = parse_qs(urlsplit(handler.path).query).get("since", [""])[0]
            return 200, [{"id": f"O-{n}", "changed": at} for n, at in self.orders.items() if at >= since], None
        self.page = page
        PAGES["/orders"] = page
        self.settings = {
            "source": {"client": {"base_url": self.url, "paginator": "single_page"},
                       "resources": [{"name": "orders", "endpoint": {"path": "orders", "incremental": {"cursor_path": "changed", "start_param": "since"}}}]},
            "full_every": 4,
            "tables": {"orders": {"from": ["orders"], "columns": {"Order No": "id", "Changed": "changed"}}},
        }

    def read(self):
        ASKED.clear()
        connect.once(self.settings, self.folder)
        since = parse_qs(urlsplit(ASKED[0][2]).query).get("since", [None])[0]
        return since, {r["Order No"]: r["Changed"] for r in self.table()}

    def test_new_and_changed_rows_join_the_whole_and_gone_ones_go_at_times(self):
        self.assertEqual(self.read(), (None, {"O-1": "2026-12-01", "O-2": "2026-12-02"}))
        del self.orders[1]
        self.orders[3] = "2026-12-03T10:00:00Z"
        # only what is new is asked for, from the newest moment, and the table stays whole
        self.assertEqual(self.read(), ("2026-12-02T10:00:00Z", {"O-1": "2026-12-01", "O-2": "2026-12-02", "O-3": "2026-12-03"}))
        self.orders[2] = "2026-12-04T10:00:00Z"
        self.assertEqual(self.read(), ("2026-12-03T10:00:00Z", {"O-1": "2026-12-01", "O-2": "2026-12-04", "O-3": "2026-12-03"}))
        self.assertEqual(self.read()[0], "2026-12-04T10:00:00Z")
        # the fourth time after a full read, all is read again
        self.assertEqual(self.read(), (None, {"O-2": "2026-12-04", "O-3": "2026-12-03"}))
        self.assertEqual(self.read()[0], "2026-12-04T10:00:00Z")

    def test_nothing_new_is_no_failure(self):
        self.read()
        self.orders.clear()
        self.assertEqual(self.read()[1], {"O-1": "2026-12-01", "O-2": "2026-12-02"})

    def test_all_is_read_when_the_settings_or_the_table_changed_or_the_last_read_failed(self):
        self.read()
        self.settings["tables"]["orders"]["columns"]["Also"] = "id"
        self.assertEqual(self.read()[0], None)
        (self.folder / "orders.csv").unlink()
        self.assertEqual(self.read()[0], None)
        PAGES["/orders"] = (404, {}, None)
        with self.assertRaises(Exception):
            connect.once(self.settings, self.folder)
        PAGES["/orders"] = self.page
        self.assertEqual(self.read()[0], "2026-12-02T10:00:00Z")

    def test_what_cannot_go_with_only_what_is_new(self):
        self.settings["source"]["resources"].append({"name": "lines", "endpoint": {"path": "orders/{resources.orders.id}/lines"}})
        with self.assertRaisesRegex(ValueError, "another's rows"):
            connect.once(self.settings, self.folder)
        self.settings["source"]["resources"][1] = "lines"
        self.settings["tables"]["orders"]["from"] = ["orders", "lines"]
        with self.assertRaisesRegex(ValueError, "or none"):
            connect.once(self.settings, self.folder)


class Database(Base):
    def setUp(self):
        super().setUp()
        self.file = self.keys / "shop.db"
        with sqlite3.connect(self.file) as db:
            db.execute("create table orders (id text primary key, customer text, placed timestamp, open boolean, card text)")
            db.executemany("insert into orders values (?, ?, ?, ?, ?)",
                           [("O-2", "Bell  Joinery", "2026-12-02 10:00:00.000000", 0, "1111"), ("O-1", None, "2026-12-01 09:00:00.000000", 1, "2222")])
        db.close()
        self.settings = {"database": {"url": f"sqlite:///{self.file}"},
                         "tables": {"orders": {"table": "orders", "columns": {"Order No": "id", "Customer": "customer", "Placed": "placed", "Open": "open"}}}}

    def test_chosen_columns_in_the_order_of_the_first(self):
        before = self.file.read_bytes()
        self.assertEqual(connect.once(self.settings, self.folder), {"orders": 2})
        self.assertEqual(self.table(), [{"Order No": "O-1", "Customer": "", "Placed": "2026-12-01", "Open": "yes"},
                                        {"Order No": "O-2", "Customer": "Bell Joinery", "Placed": "2026-12-02", "Open": "no"}])
        self.assertNotIn("1111", self.kept())
        self.assertEqual(self.file.read_bytes(), before)

    def test_more_rows_than_the_limit_is_no_table(self):
        self.settings["tables"]["orders"]["limit"] = 1
        with self.assertRaisesRegex(RuntimeError, "more than 1 rows"):
            connect.once(self.settings, self.folder)
        self.assertEqual(list(self.folder.iterdir()), [])

    def test_what_is_not_there_and_passwords_in_the_url(self):
        self.settings["tables"]["orders"]["columns"]["X"] = "nothing"
        with self.assertRaises(Exception):
            connect.once(self.settings, self.folder)
        self.settings["database"] = {"url": f"postgresql+pg8000://reader:{KEY}@127.0.0.1:1/shop"}
        code, out = self.run_it(self.settings)
        self.assertEqual(code, 1)
        self.assertNotIn(KEY, out)

    def test_a_server_that_is_not_there_says_nothing_of_the_password(self):
        self.settings["database"] = {"url": "postgresql+pg8000://reader@127.0.0.1:1/shop", "password": self.key}
        code, out = self.run_it(self.settings)
        self.assertEqual(code, 1)
        self.assertNotIn(KEY, out)


# each file of services/, and an answer as the page it cites gives it: per path, and what the tables then hold
ANSWERS = {
    "github": ({"/repos/OWNER/REPOSITORY/issues": [
                    {"html_url": "https://github.example/o/r/issues/1", "title": "Door", "user": {"login": "ann"}, "assignee": None, "state": "open",
                     "created_at": "2026-12-01T10:00:00Z", "updated_at": "2026-12-02T10:00:00Z", "closed_at": None},
                    {"html_url": "https://github.example/o/r/pull/2", "pull_request": {"url": "x"}, "title": "A pull request", "updated_at": "2026-12-02T10:00:00Z"}],
                "/repos/OWNER/REPOSITORY/pulls": [
                    {"html_url": "https://github.example/o/r/pull/2", "title": "Hinge", "user": {"login": "bo"}, "draft": False, "state": "closed",
                     "created_at": "2026-12-01T10:00:00Z", "updated_at": "2026-12-03T10:00:00Z", "merged_at": "2026-12-03T10:00:00Z",
                     "closed_at": "2026-12-03T10:00:00Z"}]},
               {"issues": ("Title", ["Door"]), "pull requests": ("Merged", ["2026-12-03"])}),
    "gitlab": ({"/projects/GROUP%2FPROJECT/issues": [
                    {"web_url": "https://gitlab.example/g/p/-/issues/1", "title": "Door", "author": {"username": "ann"}, "state": "opened",
                     "created_at": "2026-12-01T10:00:00.000Z", "updated_at": "2026-12-02T10:00:00.000Z", "due_date": "2026-12-20", "closed_at": None}],
                "/projects/GROUP%2FPROJECT/merge_requests": [
                    {"web_url": "https://gitlab.example/g/p/-/merge_requests/1", "title": "Hinge", "author": {"username": "bo"}, "draft": False,
                     "state": "merged", "created_at": "2026-12-01T10:00:00.000Z", "updated_at": "2026-12-03T10:00:00.000Z",
                     "merged_at": "2026-12-03T10:00:00.000Z", "closed_at": None}]},
               {"issues": ("Due", ["2026-12-20"]), "merge requests": ("By", ["bo"])}),
    "jira": ({"/rest/api/3/search/jql": {"isLast": True, "issues": [
                    {"key": "KEY-1", "fields": {"summary": "Door", "issuetype": {"name": "Task"}, "status": {"name": "To Do"}, "assignee": None,
                                                "created": "2026-12-01T10:00:00.000+0100", "updated": "2026-12-02T10:00:00.000+0100",
                                                "duedate": "2026-12-20", "resolutiondate": None}}]}},
             {"issues": ("Opened", ["2026-12-01"])}),
    "notion": ({"/data_sources/DATA-SOURCE-ID/query": {"has_more": False, "next_cursor": None, "results": [
                    {"url": "https://notion.example/door", "created_time": "2026-12-01T10:00:00.000Z", "last_edited_time": "2026-12-02T10:00:00.000Z",
                     "properties": {"Name": {"title": [{"plain_text": "Door"}]}, "Status": {"status": {"name": "Done"}},
                                    "Due": {"date": {"start": "2026-12-20"}}}}]}},
               {"pages": ("Due", ["2026-12-20"])}),
}


class Services(Base):
    def test_each_file_reads_the_answer_that_its_service_documents(self):
        files = sorted(f.stem for f in (HERE / "services").glob("*.json"))
        self.assertEqual(files, sorted(ANSWERS))
        for name in files:
            with self.subTest(name):
                pages, tables = ANSWERS[name]
                settings = json.loads((HERE / "services" / f"{name}.json").read_text())
                client = settings["source"]["client"]
                client["base_url"] = self.url
                (secret,) = [f for f, v in client["auth"].items() if isinstance(v, dict)]
                client["auth"][secret] = self.key
                PAGES.clear()
                PAGES.update({path: (200, answer, None) for path, answer in pages.items()})
                folder = self.folder / name
                folder.mkdir()
                connect.once(settings, folder)
                for table, (column, expected) in tables.items():
                    with (folder / f"{table}.csv").open() as f:
                        self.assertEqual([r[column] for r in csv.DictReader(f)], expected, table)


if __name__ == "__main__":
    unittest.main()
