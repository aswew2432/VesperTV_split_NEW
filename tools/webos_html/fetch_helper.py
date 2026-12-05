#!/usr/bin/env python3
"""VesperTV fetch helper for the LG TV web app (webos_html/).

Why this exists
---------------
A webOS app runs from a file:// page, so the browser treats every request
to a playlist server as cross-origin and only lets the app read the answer
when that server sends CORS headers. Most IPTV panels do not. The TV's
<video> element is not restricted this way, so streams play directly from
the provider; only the playlist, the guide and the pairing server need help.

This small program stands in for the missing headers. Run it on a computer
on the same network as the TV:

    python3 tools/webos_html/fetch_helper.py              # port 8765

Then on the TV: Settings > Fetch helper > http://<this computer's IP>:8765/fetch

What it does
------------
    GET /fetch?url=<address>[&app=1]

  * fetches <address> (http and https only) and returns the body;
  * adds Access-Control-Allow-Origin: * and exposes X-Fetch-Status, the
    status the other server answered with (the app shows it to the viewer);
  * with app=1 it also sends "X-VesperTV-App: 1", which the pairing relay
    asks for when PAIR_REQUIRE_APP=1;
  * refuses private, loopback and link-local addresses unless
    --allow-private is given, and caps the size and the time of a download.

What it does not do
-------------------
It is an open proxy for public addresses: anyone who can reach this port
can ask it to fetch a public URL. Keep it on your home network and do not
port-forward it. It also sees your playlist link, including the username
and password in it. It stores nothing.

Only the Python 3 standard library is needed (3.7 or newer).
"""

import argparse
import http.server
import ipaddress
import socket
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ALLOWED_SCHEMES = ("http", "https")
REDIRECTS = (301, 302, 303, 307, 308)
MAX_REDIRECTS = 5
CHUNK = 64 * 1024
USER_AGENT = "VesperTV-fetch-helper/1.0"


class HelperError(Exception):
    """Something the helper itself refuses or could not do."""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Keeps urllib from following redirects so each hop can be checked."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


_OPENER = urllib.request.build_opener(_NoRedirect)


def check_address(url, allow_private):
    parts = urllib.parse.urlsplit(url)
    if parts.scheme not in ALLOWED_SCHEMES:
        raise HelperError("only http and https addresses are fetched")
    if not parts.hostname:
        raise HelperError("the address has no host")
    try:
        infos = socket.getaddrinfo(parts.hostname, None, proto=socket.IPPROTO_TCP)
    except socket.gaierror:
        raise HelperError("cannot find " + parts.hostname)
    addresses = sorted({info[4][0] for info in infos})
    if not addresses:
        raise HelperError("cannot find " + parts.hostname)
    if not allow_private:
        for text in addresses:
            ip = ipaddress.ip_address(text)
            if (ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved
                    or ip.is_multicast or ip.is_unspecified):
                raise HelperError(text + " is not a public address (use --allow-private)")
    return parts


def open_upstream(url, app_header, timeout, allow_private):
    """Returns (status, headers, body) for the final address."""
    current = url
    for _ in range(MAX_REDIRECTS + 1):
        check_address(current, allow_private)
        request = urllib.request.Request(current, headers={
            "User-Agent": USER_AGENT,
            "Accept": "*/*",
            "Accept-Encoding": "identity",
        })
        if app_header:
            request.add_header("X-VesperTV-App", "1")
        try:
            response = _OPENER.open(request, timeout=timeout)
        except urllib.error.HTTPError as error:
            if error.code in REDIRECTS:
                location = error.headers.get("Location")
                error.close()
                if not location:
                    raise HelperError("the server sent a redirect without an address")
                current = urllib.parse.urljoin(current, location)
                continue
            return error.code, error.headers, error
        except urllib.error.URLError as error:
            raise HelperError("could not reach the server: %s" % (error.reason,))
        except (socket.timeout, TimeoutError):
            raise HelperError("the server did not answer in time")
        if response.getcode() in REDIRECTS:
            location = response.headers.get("Location")
            response.close()
            if not location:
                raise HelperError("the server sent a redirect without an address")
            current = urllib.parse.urljoin(current, location)
            continue
        return response.getcode(), response.headers, response
    raise HelperError("too many redirects")


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "VesperTVFetchHelper/1.0"
    protocol_version = "HTTP/1.0"

    # Filled in by main().
    max_bytes = 64 * 1024 * 1024
    timeout = 60
    allow_private = False
    quiet = False

    def log_message(self, fmt, *args):
        if not self.quiet:
            sys.stderr.write("%s  %s\n" % (time.strftime("%H:%M:%S"), fmt % args))

    def _cors(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Expose-Headers", "X-Fetch-Status, X-Fetch-Error")
        self.send_header("Cache-Control", "no-store")

    def _text(self, status, text, why=""):
        body = text.encode("utf-8")
        self.send_response(status)
        self._cors()
        if why:
            self.send_header("X-Fetch-Error", why[:300])
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors()
        self.send_header("Access-Control-Allow-Methods", "GET, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", self.headers.get("Access-Control-Request-Headers", "*"))
        self.send_header("Access-Control-Max-Age", "600")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self):
        self._text(405, "Use GET\n")

    def do_POST(self):
        self._text(405, "Use GET\n")

    def do_GET(self):
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        target = (query.get("url") or [""])[0]
        if not target:
            self._text(200, "VesperTV fetch helper is running.\n"
                            "Use GET ?url=<address> from the TV app.\n")
            return
        started = time.time()
        try:
            status, headers, body = open_upstream(target, "app" in query, self.timeout, self.allow_private)
        except HelperError as error:
            self._text(502, "The helper could not fetch that address.\n", str(error))
            return
        except Exception as error:  # never take the helper down for one request
            self._text(502, "The helper could not fetch that address.\n", "%s: %s" % (type(error).__name__, error))
            return
        try:
            length = headers.get("Content-Length")
            try:
                length = int(length) if length is not None else None
            except ValueError:
                length = None
            if length is not None and length > self.max_bytes:
                self._text(502, "The helper refused that address.\n",
                           "the answer is %d bytes, the limit is %d (see --max-mb)" % (length, self.max_bytes))
                return
            self.send_response(200)
            self._cors()
            self.send_header("X-Fetch-Status", str(status))
            self.send_header("Content-Type", headers.get("Content-Type", "application/octet-stream"))
            if headers.get("Content-Encoding"):
                self.send_header("Content-Encoding", headers["Content-Encoding"])
            if length is not None:
                self.send_header("Content-Length", str(length))
            self.end_headers()
            sent = 0
            while True:
                if time.time() - started > self.timeout * 3:
                    raise HelperError("the download took too long")
                block = body.read(CHUNK)
                if not block:
                    break
                sent += len(block)
                if sent > self.max_bytes:
                    raise HelperError("the answer is larger than %d bytes (see --max-mb)" % self.max_bytes)
                self.wfile.write(block)
            self.log_message('"%s" -> %s, %d bytes, %.1fs', target[:120], status, sent, time.time() - started)
        except HelperError as error:
            # The headers are already out; closing the connection makes the
            # TV's browser report the download as failed, which is right.
            self.log_message('"%s" -> stopped: %s', target[:120], error)
            self.close_connection = True
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        finally:
            try:
                body.close()
            except Exception:
                pass


def main(argv=None):
    parser = argparse.ArgumentParser(description="Fetch helper for the VesperTV webOS HTML app.")
    parser.add_argument("--host", default="0.0.0.0", help="address to listen on (default: every network)")
    parser.add_argument("--port", type=int, default=8765, help="port (default: 8765)")
    parser.add_argument("--max-mb", type=int, default=64, help="largest answer to pass on, in MB (default: 64)")
    parser.add_argument("--timeout", type=int, default=60, help="seconds to wait for the other server (default: 60)")
    parser.add_argument("--allow-private", action="store_true",
                        help="also fetch addresses inside your own network (off by default)")
    parser.add_argument("--quiet", action="store_true", help="do not print a line per request")
    args = parser.parse_args(argv)

    Handler.max_bytes = max(1, args.max_mb) * 1024 * 1024
    Handler.timeout = max(1, args.timeout)
    Handler.allow_private = args.allow_private
    Handler.quiet = args.quiet

    server = http.server.ThreadingHTTPServer((args.host, args.port), Handler)
    server.daemon_threads = True
    print("VesperTV fetch helper on http://%s:%d/fetch" % (args.host, args.port), flush=True)
    print("On the TV: Settings > Fetch helper > http://<this computer's IP>:%d/fetch" % args.port, flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
