#!/usr/bin/env python3
"""Serves this folder on this Mac only, and prints what sizes.html says, one line for each: tools/phone-pages/serve.py [port]"""
import functools, http.server, json, pathlib, sys


class Handler(http.server.SimpleHTTPRequestHandler):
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
