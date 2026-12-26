#!/usr/bin/env python3
"""Serves this folder on this Mac only, and prints what sizes.html says, one line for each: tools/phone-pages/serve.py [port]
sizes.html?slow=3 : its last part comes three seconds later, as from a slow server. pull.html?wait=3 : all of it does."""
import functools, http.server, json, pathlib, sys, time, urllib.parse


class Handler(http.server.SimpleHTTPRequestHandler):
    def do_GET(self):
        address = urllib.parse.urlparse(self.path)
        asked = urllib.parse.parse_qs(address.query)
        slow = asked.get("slow")
        time.sleep(min(float(asked.get("wait", ["0"])[0]), 30))
        if not slow or address.path != "/sizes.html":
            return super().do_GET()
        page = pathlib.Path(__file__).with_name("sizes.html").read_bytes()
        middle = page.index(b'<div id="full">')
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(page[:middle])
        self.wfile.flush()
        time.sleep(min(float(slow[0]), 30))
        self.wfile.write(page[middle:])

    def do_POST(self):
        news = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length", 0)), 10_000)))
        print(f"{news.pop('at'):>7} {news.pop('what'):<20} " + " ".join(f"{key}={value}" for key, value in news.items()), flush=True)
        self.send_response(204)
        self.end_headers()

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def log_message(self, *_):
        pass


port = int(sys.argv[1]) if len(sys.argv) > 1 else 8737
http.server.ThreadingHTTPServer(("127.0.0.1", port), functools.partial(Handler, directory=pathlib.Path(__file__).parent)).serve_forever()
