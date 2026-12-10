"""Argo CD through the argocd CLI (grpc-web + Cloudflare Access service token headers)."""
import datetime as dt
import hashlib
import json
import os
import re
import subprocess
import time



class ArgoError(Exception):
    pass


class Argo:
    def __init__(self, env, selector=""):
        self.selector = selector
        self.headers = []
        # Long-lived API token of a dedicated Argo account, handed to the CLI through its environment (not argv,
        # which `ps` shows). Without it the CLI's saved `argocd login` session is used.
        self.env = None
        if env.get("ARGOCD_AUTH_TOKEN"):
            if not env.get("ARGOCD_SERVER"):
                raise SystemExit("argo.env: ARGOCD_AUTH_TOKEN needs ARGOCD_SERVER (host[:port] of Argo CD)")
            self.env = {**os.environ, "ARGOCD_AUTH_TOKEN": env["ARGOCD_AUTH_TOKEN"], "ARGOCD_SERVER": env["ARGOCD_SERVER"]}
        if env.get("ARGOCD_CF_ID"):
            self.headers = ["--header", f"CF-Access-Client-Id: {env['ARGOCD_CF_ID']}",
                            "--header", f"CF-Access-Client-Secret: {env['ARGOCD_CF_SECRET']}"]

    def run(self, *args, ok_codes=(0,), timeout=180):
        p = subprocess.run(["argocd", "--grpc-web", *self.headers, *args],
                           capture_output=True, text=True, timeout=timeout, env=self.env)
        if p.returncode not in ok_codes:
            msg = (p.stderr or p.stdout).strip()
            if "token is expired" in msg or "Unauthenticated" in msg or "invalid session" in msg:
                msg = ("Argo token 无效或已吊销，检查 argo.env 的 ARGOCD_AUTH_TOKEN" if self.env
                       else "Argo 登录已过期，请重新 argocd login（或在 argo.env 配长效 ARGOCD_AUTH_TOKEN）")
            raise ArgoError(f"argocd {' '.join(args[:2])}: {msg[:400]}")
        return p

    # ---- read ----
    def apps(self):
        args = ["app", "list", "-o", "json"] + (["-l", self.selector] if self.selector else [])
        return {a["metadata"]["name"]: a for a in json.loads(self.run(*args).stdout)}

    def get(self, app, refresh=None):
        args = ["app", "get", app, "-o", "json"]
        if refresh:
            args.insert(3, "--hard-refresh" if refresh == "hard" else "--refresh")
        return json.loads(self.run(*args).stdout)

    def wait_revision(self, app, sha, contains, timeout=120):
        """Refresh until Argo renders the app at sha or a later commit (another push may land right after ours).
        contains(sha, rev) says whether rev includes sha. Returns (app json, the revision Argo is on)."""
        deadline = time.time() + timeout
        while True:
            a = self.get(app, refresh="normal")
            for rev in revisions(a):
                if rev == sha or (re.fullmatch(r"[0-9a-f]{40}", rev or "") and contains(sha, rev)):
                    return a, rev
            if time.time() > deadline:
                raise ArgoError(f"{app}: Argo 还没看到提交 {sha[:8]}（当前 {revisions(a)}）")
            time.sleep(3)

    def diff(self, app):
        """Live vs desired manifests for the app's current target revision."""
        p = self.run("app", "diff", app, ok_codes=(0, 1), timeout=300)
        return parse_diff(p.stdout)

    # ---- write ----
    def sync(self, app):
        self.run("app", "sync", app, "--async")


def revisions(a):
    s = a.get("status", {}).get("sync", {})
    return s.get("revisions") or ([s["revision"]] if s.get("revision") else [])


def _tags(images, image_prefixes):
    out = set()
    for img in images:
        repo, _, tag = img.rpartition(":")
        if repo in image_prefixes:
            out.add(tag)
    return sorted(out)


def applied_tags(a, image_prefixes):
    """Tags the last sync applied to the workload specs (what Argo's deploy notifications report)."""
    res = (((a.get("status", {}).get("operationState") or {}).get("syncResult") or {}).get("resources")) or []
    return _tags([i for r in res for i in (r.get("images") or [])], image_prefixes)


def live_tag(a, image_prefixes):
    """Tag the app's workloads are set to. Prefer the last sync's applied images: Argo's image summary also
    lists old pods that are still terminating (temporal workers drain for a long time)."""
    return applied_tags(a, image_prefixes) or _tags(a.get("status", {}).get("summary", {}).get("images") or [],
                                                    image_prefixes)


def _ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp() if s else None


def healthy_after_sync(a):
    """Healthy, and computed after the last sync finished (right after a sync Argo still shows the old health)."""
    st = a.get("status", {})
    h = st.get("health") or {}
    fin = _ts((st.get("operationState") or {}).get("finishedAt"))
    if h.get("status") != "Healthy" or not fin:
        return False
    lt, rec = _ts(h.get("lastTransitionTime")), _ts(st.get("reconciledAt"))
    return bool((lt and lt > fin) or (rec and rec - fin >= 5))


def progress(a):
    """Compact sync/rollout state for the UI."""
    st = a.get("status", {})
    op = st.get("operationState") or {}
    counts = {}
    for r in st.get("resources") or []:
        if r.get("kind") in ("Deployment", "StatefulSet", "DaemonSet"):
            h = (r.get("health") or {}).get("status", "Unknown")
            counts[h] = counts.get(h, 0) + 1
    return {"phase": op.get("phase"), "message": (op.get("message") or "")[:300],
            "started": op.get("startedAt"), "finished": op.get("finishedAt"),
            "health": st.get("health", {}).get("status"), "sync": st.get("sync", {}).get("status"),
            "workloads": counts, "revisions": revisions(a)}


_HDR = re.compile(r"^===== (\S*)/(\S+) (\S*)/(\S+) ======$")


def parse_diff(raw):
    """Split `argocd app diff` output into resources; pull out image and replica changes."""
    resources, cur = [], None
    for line in raw.splitlines():
        m = _HDR.match(line)
        if m:
            cur = {"group": m.group(1), "kind": m.group(2), "namespace": m.group(3), "name": m.group(4),
                   "action": "modify", "lines": []}
            resources.append(cur)
            continue
        if cur is None:
            continue
        if not cur["lines"] and re.match(r"^0a\d", line):
            cur["action"] = "create"
        elif not cur["lines"] and re.match(r"^\d+(,\d+)?d0$", line):
            cur["action"] = "delete"
        if line.startswith(("< ", "> ")):
            cur["lines"].append(line)
    for r in resources:
        old = [l[2:].strip() for l in r["lines"] if l.startswith("< ")]
        new = [l[2:].strip() for l in r["lines"] if l.startswith("> ")]
        img = lambda xs: [x.split(":", 1)[1].strip() for x in xs if re.match(r"^-?\s*image:\s", x)]
        rep = lambda xs: [x.split(":", 1)[1].strip() for x in xs if re.match(r"^replicas:\s", x)]
        r["images"] = {"old": img(old), "new": img(new)}
        r["replicas"] = {"old": rep(old), "new": rep(new)}
        if r["action"] != "modify":
            r["lines"] = r["lines"][:400]  # full manifest of a created/deleted object; keep it bounded
    return {"id": hashlib.sha256(raw.encode()).hexdigest()[:16], "resources": resources}


def classify(diff, old_tags, new_tags):
    """Mark each resource's changed lines as expected (mention a release tag) or unexpected."""
    tags = [t for t in set(old_tags) | set(new_tags) if t]
    unexpected = 0
    for r in diff["resources"]:
        other = []
        for l in r["lines"]:
            body = l[2:]
            if any(t in body for t in tags) or re.match(r"^\s*-?\s*image:\s", body):
                continue
            other.append(l)
        r["unexpected"] = other if r["action"] == "modify" else []
        r["flag"] = ("create" if r["action"] == "create" else "delete" if r["action"] == "delete"
                     else "replicas" if r["replicas"]["old"] or r["replicas"]["new"]
                     else "other" if other else "image")
        if r["flag"] != "image":
            unexpected += 1
    diff["unexpected"] = unexpected
    return diff
