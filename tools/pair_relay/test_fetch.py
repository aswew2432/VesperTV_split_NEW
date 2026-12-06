"""Fetch helper (/api/fetch) and pairing CORS on the relay; local only, no
credentials, nothing leaves this machine.

Run from the repository root:
    python -m unittest discover -s tools/pair_relay -p "test_*.py" -v
"""
import http.client
import http.server
import json
import re
import tempfile
import threading
import unittest
import urllib.parse
from unittest.mock import patch

import relay

SESSION = "fixture_pairing_session_01"


class _Upstream(http.server.BaseHTTPRequestHandler):
    """A tiny site the relay fetches from (always 127.0.0.1)."""

    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/ok.json":
            body = json.dumps({"ok": True, "app": self.headers.get(relay.APP_HEADER)}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
        elif self.path == "/text":
            body = b"hello"
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
        elif self.path == "/big":
            body = b"x" * 300000
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
        elif self.path == "/moved":
            self.send_response(302)
            self.send_header("Location", "/ok.json")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        elif self.path == "/loop":
            self.send_response(302)
            self.send_header("Location", "/loop")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        else:
            body = b"nope"
            self.send_response(404)
            self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


class _RelayCase(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="vesper-fetch-test-")
        self.addCleanup(self.directory.cleanup)
        self.patches = [
            patch.object(relay, "VAULT_DIR", self.directory.name),
            patch.object(relay, "REQUIRE_APP", True),
        ]
        for item in self.patches:
            item.start()
            self.addCleanup(item.stop)
        self.server = relay.ThreadingHTTPServer(("127.0.0.1", 0), relay.Handler)
        self.server.daemon_threads = True
        self.thread = threading.Thread(
            target=self.server.serve_forever, kwargs={"poll_interval": .01}, daemon=True)
        self.thread.start()
        self.addCleanup(self.close_server)

    def close_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)
        self.assertFalse(self.thread.is_alive())

    def request(self, method, path, body=None, headers=None, timeout=10):
        connection = http.client.HTTPConnection(*self.server.server_address, timeout=timeout)
        try:
            connection.request(method, path, body=body, headers=headers or {})
            response = connection.getresponse()
            return response.status, {k.lower(): v for k, v in response.getheaders()}, response.read()
        finally:
            connection.close()


class PairingCorsTests(_RelayCase):
    blob = b'{"iv":"aXY=","ct":"Y3Q="}'

    def test_preflight_allows_get_with_the_app_header(self):
        status, headers, body = self.request("OPTIONS", f"/api/s/{SESSION}")
        self.assertEqual(status, 204)
        self.assertEqual(body, b"")
        self.assertEqual(headers["access-control-allow-origin"], "*")
        self.assertEqual(headers["access-control-allow-methods"], "GET, OPTIONS")
        self.assertIn(relay.APP_HEADER, headers["access-control-allow-headers"])
        self.assertNotIn("PUT", headers["access-control-allow-methods"])

    def test_get_carries_cors_and_still_needs_the_app_header(self):
        status, headers, _ = self.request("GET", f"/api/s/{SESSION}")
        self.assertEqual(status, 403)
        self.assertEqual(headers["access-control-allow-origin"], "*")
        status, _, _ = self.request(
            "PUT", f"/api/s/{SESSION}", body=self.blob,
            headers={"Content-Type": "application/json", relay.APP_HEADER: "1"})
        self.assertEqual(status, 204)
        status, headers, body = self.request(
            "GET", f"/api/s/{SESSION}", headers={relay.APP_HEADER: "1"})
        self.assertEqual(status, 200)
        self.assertEqual(body, self.blob)
        self.assertEqual(headers["access-control-allow-origin"], "*")
        self.assertIn("X-Fetch-Status", headers["access-control-expose-headers"])
        status, headers, _ = self.request("GET", f"/api/s/{SESSION}", headers={relay.APP_HEADER: "1"})
        self.assertEqual(status, 404)                       # read once, then gone
        self.assertEqual(headers["access-control-allow-origin"], "*")

    def test_put_and_other_paths_get_no_cors(self):
        status, headers, _ = self.request(
            "PUT", f"/api/s/{SESSION}", body=self.blob,
            headers={"Content-Type": "application/json", relay.APP_HEADER: "1"})
        self.assertEqual(status, 204)
        self.assertNotIn("access-control-allow-origin", headers)
        status, headers, _ = self.request("GET", "/nope")
        self.assertEqual(status, 404)
        self.assertNotIn("access-control-allow-origin", headers)
        status, headers, _ = self.request("OPTIONS", "/nope")
        self.assertEqual(status, 404)
        self.assertNotIn("access-control-allow-origin", headers)


class FetchTests(_RelayCase):
    def setUp(self):
        super().setUp()
        self.upstream = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _Upstream)
        self.upstream.daemon_threads = True
        threading.Thread(target=self.upstream.serve_forever,
                         kwargs={"poll_interval": .01}, daemon=True).start()
        self.addCleanup(self.upstream.server_close)
        self.base = "http://127.0.0.1:%d" % self.upstream.server_address[1]
        self.patches = [
            patch.object(relay, "FETCH_ENABLED", True),
            patch.object(relay, "FETCH_ALLOW_PRIVATE", True),
            patch.object(relay, "FETCH_ALLOW_RE", None),
            patch.object(relay, "FETCH_MAX_BYTES", 64 * 1024 * 1024),
            patch.object(relay, "FETCH_PER_MIN", 600),
            patch.object(relay, "FETCH_MAX_RUNNING", 12),
        ]
        for item in self.patches:
            item.start()
            self.addCleanup(item.stop)
        relay._fetch_hits.clear()
        relay._fetch_running = 0

    def fetch(self, url, extra=""):
        path = "/api/fetch?url=" + urllib.parse.quote(url, safe="") + extra
        return self.request("GET", path, headers={"X-Real-IP": "203.0.113.7"})

    def test_off_by_default(self):
        with patch.object(relay, "FETCH_ENABLED", False):
            status, headers, _ = self.fetch(self.base + "/ok.json")
        self.assertEqual(status, 404)
        self.assertNotIn("access-control-allow-origin", headers)

    def test_body_and_headers(self):
        status, headers, body = self.fetch(self.base + "/ok.json")
        self.assertEqual(status, 200)
        self.assertEqual(json.loads(body), {"ok": True, "app": None})
        self.assertEqual(headers["access-control-allow-origin"], "*")
        self.assertEqual(headers["x-fetch-status"], "200")
        self.assertIn("X-Fetch-Status", headers["access-control-expose-headers"])
        self.assertEqual(headers["content-type"], "application/json")
        self.assertEqual(headers["cache-control"], "no-store")
        self.assertEqual(relay._fetch_running, 0)

    def test_app_parameter_becomes_the_app_header(self):
        _, _, body = self.fetch(self.base + "/ok.json", "&app=1")
        self.assertEqual(json.loads(body)["app"], "1")

    def test_the_other_servers_status_is_passed_on(self):
        status, headers, body = self.fetch(self.base + "/missing")
        self.assertEqual(status, 200)
        self.assertEqual(headers["x-fetch-status"], "404")
        self.assertEqual(body, b"nope")

    def test_redirect_is_followed_and_loop_is_stopped(self):
        _, headers, body = self.fetch(self.base + "/moved")
        self.assertEqual(headers["x-fetch-status"], "200")
        self.assertTrue(json.loads(body)["ok"])
        status, headers, _ = self.fetch(self.base + "/loop")
        self.assertEqual(status, 502)
        self.assertEqual(headers["x-fetch-error"], "too many redirects")

    def test_refusals(self):
        status, headers, _ = self.request("GET", "/api/fetch")
        self.assertEqual(status, 502)
        self.assertEqual(headers["x-fetch-error"], "no url")
        self.assertEqual(headers["access-control-allow-origin"], "*")
        status, headers, _ = self.fetch("file:///etc/passwd")
        self.assertEqual(status, 502)
        self.assertIn("only http and https", headers["x-fetch-error"])
        status, headers, _ = self.fetch("http://")
        self.assertEqual(status, 502)

    def test_private_addresses_are_refused_by_default(self):
        with patch.object(relay, "FETCH_ALLOW_PRIVATE", False):
            status, headers, body = self.fetch(self.base + "/ok.json")
        self.assertEqual(status, 502)
        self.assertIn("is not a public address", headers["x-fetch-error"])
        self.assertNotIn(b"ok", body)

    def test_optional_host_list(self):
        with patch.object(relay, "FETCH_ALLOW_RE", re.compile(r"^allowed\.test$")):
            status, headers, _ = self.fetch(self.base + "/ok.json")
        self.assertEqual(status, 502)
        self.assertIn("not on the relay's list", headers["x-fetch-error"])

    def test_size_limit(self):
        with patch.object(relay, "FETCH_MAX_BYTES", 1000):
            status, headers, _ = self.fetch(self.base + "/big")
        self.assertEqual(status, 502)
        self.assertIn("larger than the relay's limit", headers["x-fetch-error"])
        self.assertEqual(relay._fetch_running, 0)

    def test_requests_per_ip_and_running_limit(self):
        with patch.object(relay, "FETCH_PER_MIN", 2):
            self.assertEqual(self.fetch(self.base + "/text")[0], 200)
            self.assertEqual(self.fetch(self.base + "/text")[0], 200)
            status, headers, _ = self.fetch(self.base + "/text")
        self.assertEqual(status, 429)
        self.assertIn("too many requests", headers["x-fetch-error"])
        relay._fetch_hits.clear()
        with patch.object(relay, "FETCH_MAX_RUNNING", 0):
            status, headers, _ = self.fetch(self.base + "/text")
        self.assertEqual(status, 429)
        self.assertIn("busy", headers["x-fetch-error"])
        self.assertEqual(relay._fetch_running, 0)

    def test_preflight(self):
        status, headers, body = self.request("OPTIONS", "/api/fetch?url=x")
        self.assertEqual(status, 204)
        self.assertEqual(body, b"")
        self.assertEqual(headers["access-control-allow-origin"], "*")
        self.assertEqual(headers["access-control-allow-methods"], "GET, OPTIONS")


if __name__ == "__main__":
    unittest.main()
