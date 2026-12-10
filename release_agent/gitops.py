"""Own clones of the gitops repos: read the current tags, plan tag edits, and commit + push them."""
import hashlib
import json
import subprocess
import threading
from collections import defaultdict

from . import locate
from .config import DATA_DIR

BRANCH = "main"
_locks = defaultdict(threading.Lock)


class GitError(Exception):
    pass


class StalePlan(Exception):
    """origin/main moved so the edit differs from what the user approved."""

    def __init__(self, plan):
        super().__init__("plan changed")
        self.plan = plan


def _git(repo_dir, *args, check=True):
    p = subprocess.run(["git", "-C", str(repo_dir), *args], capture_output=True, text=True, timeout=120)
    if check and p.returncode:
        raise GitError(f"git {' '.join(args)}: {(p.stderr or p.stdout).strip()[:500]}")
    return p.stdout


class Repos:
    def __init__(self, services):
        self.services = services
        self.root = DATA_DIR / "repos"
        self.root.mkdir(parents=True, exist_ok=True)

    def dir(self, name):
        return self.root / name

    def ensure(self, name):
        d = self.dir(name)
        if not (d / ".git").exists():
            subprocess.run(["git", "clone", "-q", "-c", "credential.helper=", "-c",
                            "credential.helper=!gh auth git-credential", self.services.repos[name], str(d)],
                           check=True, capture_output=True, text=True, timeout=300)
        return d

    def fetch(self, name):
        d = self.ensure(name)
        with _locks[name]:
            _git(d, "fetch", "-q", "origin", BRANCH)
        return _git(d, "rev-parse", f"origin/{BRANCH}").strip()

    def contains(self, name, ancestor, rev):
        """Is commit ancestor part of rev's history? Fetches once if rev is unknown locally."""
        d = self.dir(name)
        p = subprocess.run(["git", "-C", str(d), "merge-base", "--is-ancestor", ancestor, rev], capture_output=True)
        if p.returncode not in (0, 1):
            self.fetch(name)
            p = subprocess.run(["git", "-C", str(d), "merge-base", "--is-ancestor", ancestor, rev], capture_output=True)
        return p.returncode == 0

    def show(self, name, path, rev=f"origin/{BRANCH}"):
        return _git(self.dir(name), "show", f"{rev}:{path}")

    # ---- reading ----
    def current_tags(self):
        """{app: {"tag", "file", "line"} or {"error"}} on origin/main (first target is the app's tag)."""
        out = {}
        for app in self.services.apps.values():
            t = app.targets[0]
            try:
                line, tag = locate.current_tag(self.show(app.repo, t.file), t)
                out[app.name] = {"tag": tag, "file": t.file, "line": line}
            except (GitError, locate.LocateError) as e:
                out[app.name] = {"error": str(e)}
        return out

    # ---- planning ----
    def plan(self, releases, rev=f"origin/{BRANCH}"):
        """Edits for [{"app","tag"}]: one entry per target line whose tag changes."""
        edits = []
        files = {}
        for r in releases:
            app = self.services.apps[r["app"]]
            for t in app.targets:
                key = (app.repo, t.file)
                if key not in files:
                    files[key] = self.show(app.repo, t.file, rev)
                text = files[key]
                new_text, line, old_line, new_line = locate.replace_tag(text, t, r["tag"])
                _, old_tag = locate.current_tag(text, t)
                if old_tag == r["tag"]:
                    continue
                files[key] = new_text
                edits.append({"app": app.name, "repo": app.repo, "file": t.file, "line": line,
                              "old_tag": old_tag, "new_tag": r["tag"], "old_line": old_line, "new_line": new_line})
        return edits

    @staticmethod
    def plan_id(edits):
        key = [(e["repo"], e["file"], e["line"], e["old_line"], e["new_line"]) for e in edits]
        return hashlib.sha256(json.dumps(key, ensure_ascii=False).encode()).hexdigest()[:16]

    # ---- writing ----
    def push(self, releases, approved, message_for):
        """Re-plan on a fresh origin/main; push only if it is exactly what was approved: one plan_id for all the
        edits, or {app: plan_id} per app (pushing some apps of a release ahead of the others).
        message_for(repo, edits) -> commit message. Returns {repo: sha}."""
        repos = sorted({self.services.apps[r["app"]].repo for r in releases})
        for name in repos:
            self.fetch(name)
        edits = self.plan(releases)
        if isinstance(approved, dict):
            ok = set(approved) == {r["app"] for r in releases} and all(
                self.plan_id([e for e in edits if e["app"] == app]) == pid for app, pid in approved.items())
        else:
            ok = self.plan_id(edits) == approved
        if not ok:
            raise StalePlan(edits)
        shas = {}
        for name in repos:
            mine = [e for e in edits if e["repo"] == name]
            if not mine:
                continue
            d = self.dir(name)
            with _locks[name]:
                _git(d, "checkout", "-q", "-B", BRANCH, f"origin/{BRANCH}")
                _git(d, "reset", "-q", "--hard", f"origin/{BRANCH}")
                for e in mine:
                    t = next(t for t in self.services.apps[e["app"]].targets if t.file == e["file"])
                    p = d / e["file"]
                    new_text, line, _, new_line = locate.replace_tag(p.read_text(), t, e["new_tag"])
                    if line != e["line"] or new_line != e["new_line"]:
                        raise GitError(f"{e['file']}:{line} changed while editing")
                    p.write_text(new_text)
                    _git(d, "add", e["file"])
                _git(d, "commit", "-q", "-m", message_for(name, mine))
                p = subprocess.run(["git", "-C", str(d), "push", "-q", "origin", f"HEAD:{BRANCH}"],
                                   capture_output=True, text=True, timeout=120)
                if p.returncode:
                    _git(d, "reset", "-q", "--hard", f"origin/{BRANCH}")
                    raise GitError(f"push {name} rejected: {p.stderr.strip()[:300]}")
                shas[name] = _git(d, "rev-parse", "HEAD").strip()
        return shas
