"""SQLite: issues seen, what was extracted from them, and an audit log of every push/sync."""
import json
import sqlite3
import threading
import time

from .config import DATA_DIR

SCHEMA = """
create table if not exists issues (
  identifier text primary key, linear_id text, title text, url text, state text,
  created_at text, updated_at text, text_hash text,
  extraction text, extracted_at real, override text, dismissed integer default 0
);
create table if not exists ops (
  id integer primary key autoincrement, ts real, identifier text, app text, kind text, status text, detail text
);
"""


class Store:
    def __init__(self, path=None):
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        self.db = sqlite3.connect(path or DATA_DIR / "state.db", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.executescript(SCHEMA)
        self.lock = threading.RLock()  # one connection shared by all threads: reads need it too

    def issue(self, ident):
        with self.lock:
            r = self.db.execute("select * from issues where identifier=?", (ident,)).fetchone()
            return self._row(r) if r else None

    def issues(self):
        with self.lock:
            return [self._row(r) for r in self.db.execute("select * from issues order by created_at desc").fetchall()]

    @staticmethod
    def _row(r):
        d = dict(r)
        for k in ("extraction", "override"):
            d[k] = json.loads(d[k]) if d[k] else None
        return d

    def upsert_issue(self, i, text_hash):
        with self.lock, self.db:
            self.db.execute("""insert into issues(identifier, linear_id, title, url, state, created_at, updated_at, text_hash)
                values(?,?,?,?,?,?,?,?) on conflict(identifier) do update set
                title=excluded.title, url=excluded.url, state=excluded.state, updated_at=excluded.updated_at""",
                            (i["identifier"], i["id"], i["title"], i["url"], i["state"]["name"], i["createdAt"],
                             i["updatedAt"], text_hash))

    def set(self, ident, **kw):
        cols = ", ".join(f"{k}=?" for k in kw)
        vals = [json.dumps(v, ensure_ascii=False) if isinstance(v, (dict, list)) else v for v in kw.values()]
        with self.lock, self.db:
            self.db.execute(f"update issues set {cols} where identifier=?", (*vals, ident))

    def log(self, ident, app, kind, status, **detail):
        with self.lock, self.db:
            self.db.execute("insert into ops(ts, identifier, app, kind, status, detail) values(?,?,?,?,?,?)",
                            (time.time(), ident, app, kind, status, json.dumps(detail, ensure_ascii=False)))

    def ops(self, ident=None, limit=50):
        q, a = "select * from ops", ()
        if ident:
            q, a = q + " where identifier=?", (ident,)
        with self.lock:
            rows = self.db.execute(q + " order by id desc limit ?", (*a, limit)).fetchall()
        return [{**dict(r), "detail": json.loads(r["detail"] or "{}")} for r in rows]
