"""HTTP API for the Mac panel (and the CLI). Listens on 127.0.0.1 only; reach it through ssh -L."""
import json
import re
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from .engine import Conflict, Engine

POLL_SECONDS = 30


def make_handler(engine, token):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, fmt, *args):
            if not self.path.startswith("/api/events"):
                super().log_message(fmt, *args)

        def _auth(self):
            if not token or self.headers.get("Authorization") == f"Bearer {token}":
                return True
            self._json(401, {"error": "unauthorized"})
            return False

        def _json(self, code, obj):
            body = json.dumps(obj, ensure_ascii=False, default=str).encode()
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _body(self):
            n = int(self.headers.get("Content-Length") or 0)
            return json.loads(self.rfile.read(n) or b"{}") if n else {}

        def do_GET(self):
            if not self._auth():
                return
            if self.path == "/api/state":
                return self._json(200, engine.state())
            if self.path.startswith("/api/ops"):
                m = re.search(r"issue=([\w-]+)", self.path)
                return self._json(200, engine.store.ops(m and m.group(1)))
            if self.path == "/api/events":
                return self._events()
            self._json(404, {"error": "not found"})

        def _events(self):
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            seen = -1
            try:
                while True:
                    with engine.cond:
                        if engine.version == seen:
                            engine.cond.wait(timeout=15)
                    if engine.version != seen:
                        seen = engine.version
                        data = json.dumps(engine.state(), ensure_ascii=False, default=str)
                        self.wfile.write(f"event: state\ndata: {data}\n\n".encode())
                    else:
                        self.wfile.write(b": keepalive\n\n")
                    self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                return

        def do_POST(self):
            if not self._auth():
                return
            try:
                b = self._body()
                p = self.path
                if p == "/api/poll":
                    threading.Thread(target=engine.poll, daemon=True).start()
                    return self._json(202, {"ok": True})
                m = re.fullmatch(r"/api/tasks/([\w-]+)/(push|dismiss|undismiss|override|reextract)", p)
                if m:
                    ident, act = m.groups()
                    if act == "push":
                        return self._json(200, {"shas": engine.push(ident, b.get("plan_id"), b.get("apps"))})
                    if act in ("dismiss", "undismiss"):
                        engine.dismiss(ident, act == "dismiss")
                        return self._json(200, {"ok": True})
                    if act == "override":
                        engine.override(ident, b.get("releases"))
                        return self._json(200, {"ok": True})
                    if act == "reextract":
                        return self._json(200, engine.reextract(ident))
                m = re.fullmatch(r"/api/tasks/([\w-]+)/apps/([\w-]+)/(diff|sync)", p)
                if m:
                    ident, app, act = m.groups()
                    if act == "diff":
                        return self._json(200, engine.diff(ident, app))
                    engine.sync(ident, app, b["diff_id"])
                    return self._json(202, {"ok": True})
                self._json(404, {"error": "not found"})
            except Conflict as e:
                self._json(409, {"error": str(e), **e.payload})
            except (KeyError, ValueError) as e:
                self._json(400, {"error": str(e)})
            except Exception as e:
                traceback.print_exc()
                self._json(500, {"error": str(e)[:500]})

    return H


def poll_loop(engine):
    while True:
        try:
            engine.poll()
        except Exception:
            traceback.print_exc()
        time.sleep(POLL_SECONDS)


def serve(host="127.0.0.1", port=8791):
    engine = Engine()
    token = engine.env.get("RA_TOKEN", "")
    threading.Thread(target=poll_loop, args=(engine,), daemon=True).start()
    srv = ThreadingHTTPServer((host, port), make_handler(engine, token))
    srv.daemon_threads = True
    print(f"release-agent on http://{host}:{port}", flush=True)
    srv.serve_forever()
