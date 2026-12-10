"""The release pipeline: Linear issue → tags → git edit → push → Argo diff → sync → watch."""
import concurrent.futures as cf
import datetime as dt
import hashlib
import threading
import time
import traceback

from . import argo as argo_mod
from . import extract, gitops, linear, registry
from .config import load_env, load_services, version_key
from .store import Store

LOOKBACK_DAYS = 21
AI_RETRY_SECONDS = 600
SYNC_TIMEOUT = 30 * 60


class Conflict(Exception):
    """What the user approved no longer matches reality; payload has the fresh view."""

    def __init__(self, msg, payload):
        super().__init__(msg)
        self.payload = payload


class Engine:
    def __init__(self):
        self.env = load_env()
        self.svc = load_services()
        self.store = Store()
        self.repos = gitops.Repos(self.svc)
        self.argo = argo_mod.Argo(self.env, self.svc.argo_selector)
        self.linear = linear.Linear(self.env["LINEAR_API_KEY"])
        self.registry = registry.Registry(self.env)
        self.world = {"git": {}, "head": {}, "live": {}, "apps": {}, "open": set(), "polled_at": None,
                      "errors": {}}
        self.diffs = {}     # (ident, app) -> {"rev", "diff", "at"}
        self.busy = {}      # (ident, app|"*") -> what is running
        self.watch = {}     # (ident, app) -> sync progress
        self.errors = {}    # (ident, app|"*") -> last action error
        self.version = 0
        self.cond = threading.Condition()
        self.poll_lock = threading.Lock()

    def changed(self):
        with self.cond:
            self.version += 1
            self.cond.notify_all()

    # ------------------------------------------------------------------ polling
    def poll(self):
        with self.poll_lock:
            errs = {}
            try:
                for name in self.svc.repos:
                    self.world["head"][name] = self.repos.fetch(name)
                self.world["git"] = self.repos.current_tags()
            except Exception as e:
                errs["git"] = str(e)[:300]
            self.refresh_argo(errs)
            try:
                self.poll_linear()
            except Exception as e:
                errs["linear"] = str(e)[:300]
            self.registry.creds = registry.Registry(load_env()).creds  # pick up registry.env edits
            self._check_images()
            self.world["errors"] = errs
            self.world["polled_at"] = time.time()
        self.changed()
        self._autodiff()

    def _pending_items(self):
        for row in self.store.issues():
            if row["identifier"] in self.world["open"] and not row["dismissed"]:
                t = self.task(row)
                for it in t["items"]:
                    if it["state"] in ("planned", "pushed"):
                        yield row["identifier"], it

    def _check_images(self):
        jobs = {(img, it["tag"]) for _, it in self._pending_items() for img in self.svc.apps[it["app"]].images}
        if jobs:
            with cf.ThreadPoolExecutor(6) as ex:
                list(ex.map(lambda j: self.registry.cached(*j), jobs))

    def image_status(self, app, tag, fresh=False):
        imgs = self.svc.apps[app].images
        if fresh:
            return registry.summarize([(i, self.registry.cached(i, tag, fresh=True)) for i in imgs])
        return registry.summarize([(i, self.registry.peek(i, tag)) for i in imgs])

    def _require_images(self, items):
        bad = []
        for it in items:
            s = self.image_status(it["app"], it["tag"], fresh=True)
            if s["status"] == "missing":
                bad += [f"{m}:{it['tag']}" for m in s["missing"]]
        if bad:
            self.changed()
            raise Conflict("镜像不存在：" + "、".join(bad), {"missing": bad})

    def _autodiff(self):
        """Pushed items without an Argo diff get one in the background (after a push, or after a restart)."""
        for row in self.store.issues():
            if row["identifier"] not in self.world["open"] or row["dismissed"]:
                continue
            for it in self.task(row)["items"]:
                key = (row["identifier"], it["app"])
                if it["state"] == "pushed" and key not in self.diffs and not self.busy.get(key) \
                        and not self.errors.get(key):
                    threading.Thread(target=self._diff_quiet, args=key, daemon=True).start()

    def refresh_argo(self, errs=None):
        try:
            apps = self.argo.apps()
            self.world["apps"] = {n: argo_mod.progress(a) for n, a in apps.items()}
            # live = the app's main (first-listed) image; the rest are only checked for existence
            self.world["live"] = {n: argo_mod.live_tag(apps[n], a.images[:1]) if n in apps else []
                                  for n, a in self.svc.apps.items()}
        except Exception as e:
            if errs is not None:
                errs["argo"] = str(e)[:300]

    def poll_linear(self):
        since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=LOOKBACK_DAYS)).isoformat()
        issues = self.linear.open_assigned(since)
        self.world["open"] = {i["identifier"] for i in issues}
        todo = []
        for i in issues:
            text = linear.issue_text(i)
            h = hashlib.sha256(text.encode()).hexdigest()[:16]
            row = self.store.issue(i["identifier"])
            self.store.upsert_issue(i, h)
            ex = row and row["extraction"]
            stale = (not ex or row["text_hash"] != h
                     or (ex.get("model") is None and time.time() - (row["extracted_at"] or 0) > AI_RETRY_SECONDS))
            if stale:
                todo.append((i["identifier"], text, h))
        if todo:
            live = {a: (self.world["git"].get(a) or {}).get("tag") for a in self.svc.apps}
            with cf.ThreadPoolExecutor(4) as ex:
                for ident, h, res in ex.map(lambda t: (t[0], t[2], extract.extract(self.env, self.svc, t[1], live)), todo):
                    self.store.set(ident, extraction=res, extracted_at=time.time(), text_hash=h)

    def reextract(self, ident):
        i = self.linear.issue(ident)
        text = linear.issue_text(i)
        live = {a: (self.world["git"].get(a) or {}).get("tag") for a in self.svc.apps}
        res = extract.extract(self.env, self.svc, text, live)
        self.store.upsert_issue(i, "")
        self.store.set(ident, extraction=res, extracted_at=time.time(),
                       text_hash=hashlib.sha256(text.encode()).hexdigest()[:16])
        self.changed()
        return res

    # ------------------------------------------------------------------ view
    def releases_of(self, row):
        if row["override"] is not None:
            return row["override"], False
        ex = row["extraction"] or {}
        return ex.get("releases") or [], bool(ex.get("rollback"))

    def task(self, row):
        ident = row["identifier"]
        releases, rollback = self.releases_of(row)
        items = []
        for r in releases:
            app = r["app"]
            git = (self.world["git"].get(app) or {}).get("tag")
            live = self.world["live"].get(app) or []
            w = self.watch.get((ident, app))
            if w and not w.get("done"):
                st = "syncing"
            elif live == [r["tag"]] or (w and w.get("result") == "ok"):
                st = "done"
            elif git == r["tag"]:
                st = "pushed"
            elif git and not rollback and version_key(r["tag"]) < version_key(git):
                st = "older"
            else:
                st = "planned"
            image = self.image_status(app, r["tag"]) if st in ("planned", "pushed") else None
            items.append({**r, "git_tag": git, "live_tags": live, "state": st, "image": image,
                          "argo": self.world["apps"].get(app), "diff": self.diffs.get((ident, app)),
                          "sync": w, "busy": self.busy.get((ident, app)), "error": self.errors.get((ident, app))})
        planned = [i for i in items if i["state"] == "planned"]
        edits, plan_err = [], None
        if planned:
            try:
                edits = self.repos.plan(planned)
            except Exception as e:
                plan_err = str(e)[:300]
        for i in planned:   # per-app approval, to push one app of the release ahead of the others
            mine = [e for e in edits if e["app"] == i["app"]]
            i["plan_id"] = gitops.Repos.plan_id(mine) if mine else None
        states = {i["state"] for i in items}
        ex = row["extraction"] or {}
        if states & {"planned", "pushed", "syncing"}:
            status = "active"
        elif any(w.get("done") and time.time() - w.get("finished_at", 0) < 3600
                 for (i_, _), w in self.watch.items() if i_ == ident):
            status = "finished"
        elif not items and (ex.get("is_release") or ex.get("problems")) and row["override"] is None:
            status = "needs_input"
        elif items and states <= {"done"}:
            status = "done"
        elif items and states <= {"done", "older"}:
            status = "outdated"
        else:
            status = "not_release"
        return {"identifier": ident, "title": row["title"], "url": row["url"], "linear_state": row["state"],
                "created_at": row["created_at"], "status": status, "rollback": rollback,
                "visible": status in ("active", "finished", "needs_input") and not row["dismissed"],
                "extraction": {k: ex.get(k) for k in ("model", "seconds", "notes", "ignored", "problems", "is_release")},
                "override": row["override"] is not None, "items": items,
                "plan": {"edits": edits, "id": gitops.Repos.plan_id(edits) if edits else None, "error": plan_err},
                "busy": self.busy.get((ident, "*")), "error": self.errors.get((ident, "*"))}

    def state(self):
        tasks = [self.task(r) for r in self.store.issues() if r["identifier"] in self.world["open"]]
        order = {"active": 0, "needs_input": 1, "finished": 2}
        tasks.sort(key=lambda t: (order.get(t["status"], 9), t["created_at"]), reverse=False)
        return {"version": self.version, "polled_at": self.world["polled_at"], "errors": self.world["errors"],
                "apps": list(self.svc.apps), "tasks": tasks}

    def _row(self, ident):
        row = self.store.issue(ident)
        if not row:
            raise KeyError(ident)
        return row

    def _item(self, ident, app):
        t = self.task(self._row(ident))
        it = next((i for i in t["items"] if i["app"] == app), None)
        if not it:
            raise KeyError(f"{ident}/{app}")
        return t, it

    # ------------------------------------------------------------------ actions
    def _run(self, key, what, fn):
        if self.busy.get(key):
            raise Conflict(f"正在{self.busy[key]}", {})
        self.busy[key] = what
        self.errors.pop(key, None)
        self.changed()
        try:
            return fn()
        except Conflict:
            raise
        except Exception as e:
            self.errors[key] = str(e)[:500]
            traceback.print_exc()
            raise
        finally:
            self.busy.pop(key, None)
            self.changed()

    def push(self, ident, plan_id=None, apps=None):
        """Push the release's Git edits: all of them (plan_id = task plan id), or only some apps
        (apps = {app: that item's plan_id})."""
        row = self._row(ident)
        t = self.task(row)
        planned = [i for i in t["items"] if i["state"] == "planned"]
        if apps:
            unknown = set(apps) - {i["app"] for i in planned}
            if unknown:
                raise Conflict(f"不是待推送的应用：{'、'.join(sorted(unknown))}", {"task": t})
            planned = [i for i in planned if i["app"] in apps]
        if not planned:
            raise Conflict("没有待推送的改动", {"task": t})
        approved = dict(apps) if apps else plan_id
        names = {i["app"] for i in planned}

        def message(repo, edits):
            apps = list(dict.fromkeys(f"{e['app']} {e['new_tag']}" for e in edits))
            lines = "\n".join(f"- {e['file']}:{e['line']} {e['old_tag']} → {e['new_tag']}" for e in edits)
            return f"🔧 chore(release): {', '.join(apps)} ({ident})\n\n{row['title']}\n{row['url']}\n\n{lines}\n\nvia release-agent"

        def go():
            self._require_images(planned)
            try:
                shas = self.repos.push(planned, approved, message)
            except gitops.StalePlan as e:
                raise Conflict("远端已变化，请重新确认改动", {"edits": e.plan, "id": gitops.Repos.plan_id(e.plan)})
            self.store.log(ident, ",".join(i["app"] for i in planned), "push", "ok", shas=shas,
                           edits=[e for e in t["plan"]["edits"] if e["app"] in names])
            for name, sha in shas.items():
                self.world["head"][name] = sha
            self.world["git"] = self.repos.current_tags()
            for i in planned:
                threading.Thread(target=self._diff_quiet, args=(ident, i["app"]), daemon=True).start()
            return shas

        return self._run((ident, "*"), "推送", go)

    def _diff_quiet(self, ident, app):
        try:
            self.diff(ident, app)
        except Exception:
            pass

    def _fresh_diff(self, ident, app, item):
        repo = self.svc.apps[app].repo
        sha = self.repos.fetch(repo)
        _, rev = self.argo.wait_revision(app, sha, lambda a, b: self.repos.contains(repo, a, b))
        d = argo_mod.classify(self.argo.diff(app), item["live_tags"] + [item["git_tag"] or ""], [item["tag"]])
        self.diffs[(ident, app)] = {"rev": rev, "diff": d, "at": time.time()}
        return d

    def diff(self, ident, app):
        _, it = self._item(ident, app)
        return self._run((ident, app), "计算 Argo diff", lambda: self._fresh_diff(ident, app, it))

    def sync(self, ident, app, diff_id):
        _, it = self._item(ident, app)
        if it["state"] != "pushed":
            raise Conflict(f"{app} 当前状态是 {it['state']}，不能同步", {})

        def go():
            cur = self.argo.get(app)
            if (cur.get("status", {}).get("operationState") or {}).get("phase") == "Running":
                raise Conflict(f"{app} 已经有一个操作在跑", {})
            self._require_images([it])
            d = self._fresh_diff(ident, app, it)
            if d["id"] != diff_id:
                raise Conflict("Argo diff 已变化，请重新确认", {"diff": d})
            self.argo.sync(app)
            self.store.log(ident, app, "sync", "started", diff_id=diff_id, rev=self.diffs[(ident, app)]["rev"])
            self.watch[(ident, app)] = {"started_at": time.time(), "done": False, "progress": None, "tag": it["tag"]}
            threading.Thread(target=self._watch, args=(ident, app), daemon=True).start()

        return self._run((ident, app), "同步", go)

    def _watch(self, ident, app):
        w = self.watch[(ident, app)]
        want = w["tag"]
        degraded_since = None
        while True:
            time.sleep(4)
            try:
                a = self.argo.get(app)
            except Exception as e:
                w["progress"] = {"error": str(e)[:200]}
                self.changed()
                continue
            p = argo_mod.progress(a)
            applied = argo_mod.applied_tags(a, self.svc.apps[app].images[:1])
            p["live_tags"] = argo_mod.live_tag(a, self.svc.apps[app].images[:1])
            w["progress"] = p
            started = p.get("started") and dt.datetime.fromisoformat(p["started"].replace("Z", "+00:00")).timestamp()
            ours = started and started >= w["started_at"] - 10
            result = None
            if ours and p["phase"] in ("Failed", "Error"):
                result = "failed"
            elif ours and p["phase"] == "Succeeded":
                if applied and applied != [want]:
                    result = "failed"
                    p["message"] = f"sync 下发的镜像是 {applied}，不是 {want}"
                elif argo_mod.healthy_after_sync(a):
                    result = "ok"
                elif p["health"] == "Degraded":
                    degraded_since = degraded_since or time.time()
                    if time.time() - degraded_since > 180:
                        result = "degraded"
                else:
                    degraded_since = None
            if not result and time.time() - w["started_at"] > SYNC_TIMEOUT:
                result = "timeout"
            if result:
                w.update(done=True, result=result, finished_at=time.time())
                self.store.log(ident, app, "sync", result, progress=p)
                self.refresh_argo()
                if result == "ok" and self.env.get("RA_LINEAR_COMMENT") == "1":
                    self._comment(ident, app, want)
            self.changed()
            if result:
                return

    def _comment(self, ident, app, tag):
        try:
            row = self._row(ident)
            when = dt.datetime.now().strftime("%m-%d %H:%M")
            self.linear.comment(row["linear_id"], f"✅ `{app}` 已发布 `{tag}`（Argo sync 完成，Healthy，{when}）")
        except Exception:
            traceback.print_exc()

    def override(self, ident, releases):
        """releases=None clears the override and goes back to what the AI extracted."""
        if releases is None:
            self.store.set(ident, override=None)
            self.changed()
            return
        clean = []
        for r in releases:
            a = self.svc.apps.get(r.get("app"))
            if not a or not a.valid_tag(r.get("tag", "")):
                raise ValueError(f"非法的应用或 tag：{r}")
            clean.append({"app": a.name, "tag": r["tag"], "evidence": "手动填写", "evidence_ok": True})
        self.store.set(ident, override=clean)
        self.changed()

    def dismiss(self, ident, value=True):
        self.store.set(ident, dismissed=1 if value else 0)
        self.changed()
