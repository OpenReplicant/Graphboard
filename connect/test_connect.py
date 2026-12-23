"""python -m unittest, in the image; the service is a small one on this machine."""
import csv
import json
import socket
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

import connect

PAGES = {}


class Service(BaseHTTPRequestHandler):
    def do_GET(self):
        code, body, following = PAGES.get(self.path.split("&")[0], (404, {}, None))
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        if following:
            self.send_header("Link", f'<http://127.0.0.1:{self.server.server_port}{following}>; rel="next"')
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def log_message(self, *_):
        pass


def order(n, **more):
    return {"id": f"O-{n}", "customer": {"name": "Bell  Joinery\nLtd"}, "at": f"2026-12-0{n}T10:00:00Z", "paid": None, "open": True, **more}


class Connect(unittest.TestCase):
    def setUp(self):
        self.server = HTTPServer(("127.0.0.1", 0), Service)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.folder = Path(tmp.name)
        PAGES.clear()
        PAGES["/orders"] = (200, [order(1), order(2)], "/orders?page=2")
        PAGES["/orders?page=2"] = (200, [order(3, paid="2026-12-09T08:00:00+01:00"), order(1)], None)
        self.settings = {
            "source": {"client": {"base_url": f"http://127.0.0.1:{self.server.server_port}/", "paginator": "header_link"}, "resources": ["orders"]},
            "tables": {"orders": {"from": ["orders"], "columns": {"Order No": "id", "Customer": "customer.name", "Placed": "at", "Paid": "paid", "Open": "open"}}},
        }

    def table(self):
        with (self.folder / "orders.csv").open() as f:
            return list(csv.DictReader(f))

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

    def test_pages_are_not_guessed_and_names_stay_in_the_folder(self):
        del self.settings["source"]["client"]["paginator"]
        with self.assertRaisesRegex(ValueError, "paginator"):
            connect.once(self.settings, self.folder)
        self.settings["source"]["client"]["paginator"] = "header_link"
        self.settings["tables"] = {"../x": self.settings["tables"]["orders"]}
        with self.assertRaisesRegex(ValueError, "not a name"):
            connect.once(self.settings, self.folder)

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


if __name__ == "__main__":
    unittest.main()
