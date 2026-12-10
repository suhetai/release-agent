"""Does image:tag exist? Harbor-style registries (Harbor, Tencent TCR, ...): token with basic auth, then HEAD the manifest.

Credentials: ~/.config/release-agent/registry.env, one line per registry host (pull-only accounts):
    REGISTRY_registry.example.com=<user>:<password>
    REGISTRY_harbor.example.com=robot$project+release-agent:<secret>
"""
import base64
import json
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

ACCEPT = ", ".join([
    "application/vnd.oci.image.index.v1+json",
    "application/vnd.docker.distribution.manifest.list.v2+json",
    "application/vnd.docker.distribution.manifest.v2+json",
    "application/vnd.oci.image.manifest.v1+json",
])
# Cloudflare in front of a registry blocks Python's default User-Agent ("error code: 1010")
UA = "release-agent/1.0"
RECHECK_MISSING = 30   # seconds: a missing tag may finish building any minute


class Registry:
    def __init__(self, env):
        self.creds = {k[len("REGISTRY_"):]: v for k, v in env.items() if k.startswith("REGISTRY_") and ":" in v}
        self.tokens = {}   # (host, repo) -> (token, expires)
        self.cache = {}    # (image, tag) -> {"exists": bool|None, "detail": str, "at": ts}
        self.lock = threading.Lock()

    def _token(self, host, repo):
        key = (host, repo)
        tok = self.tokens.get(key)
        if tok and tok[1] > time.time():
            return tok[0]
        user, _, pw = self.creds[host].partition(":")
        q = urllib.parse.urlencode({"service": "harbor-registry", "scope": f"repository:{repo}:pull"})
        req = urllib.request.Request(f"https://{host}/service/token?{q}", headers={"User-Agent": UA,
            "Authorization": "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()})
        with urllib.request.urlopen(req, timeout=15) as r:
            d = json.load(r)
        token = d.get("token") or d.get("access_token")
        self.tokens[key] = (token, time.time() + min(int(d.get("expires_in") or 300), 1800) - 30)
        return token

    def check(self, image, tag):
        """{"exists": True/False/None, "detail"}; None = could not tell (no creds, auth or network error)."""
        host, _, repo = image.partition("/")
        if host not in self.creds:
            return {"exists": None, "detail": f"没有 {host} 的凭据"}
        try:
            req = urllib.request.Request(f"https://{host}/v2/{repo}/manifests/{urllib.parse.quote(tag)}", method="HEAD",
                                         headers={"Authorization": f"Bearer {self._token(host, repo)}", "Accept": ACCEPT,
                                                  "User-Agent": UA})
            try:
                with urllib.request.urlopen(req, timeout=15):
                    return {"exists": True, "detail": ""}
            except urllib.error.HTTPError as e:
                if e.code == 404:
                    return {"exists": False, "detail": "tag 不存在"}
                if e.code in (401, 403):
                    self.tokens.pop((host, repo), None)
                    return {"exists": None, "detail": f"{host} 拒绝访问（{e.code}），检查凭据权限"}
                return {"exists": None, "detail": f"HTTP {e.code}"}
        except Exception as e:
            return {"exists": None, "detail": str(e)[:150]}

    def cached(self, image, tag, fresh=False):
        """Check with caching: a found tag stays found; missing/unknown are re-checked after RECHECK_MISSING."""
        key = (image, tag)
        c = self.cache.get(key)
        if not fresh and c and (c["exists"] or time.time() - c["at"] < RECHECK_MISSING):
            return c
        r = {**self.check(image, tag), "at": time.time()}
        with self.lock:
            self.cache[key] = r
        return r

    def peek(self, image, tag):
        return self.cache.get((image, tag))


def summarize(results):
    """[(image, result)] -> {"status": ok|missing|unknown|pending, "missing": [...], "unknown": [...], "detail"}."""
    if any(r is None for _, r in results):
        return {"status": "pending", "missing": [], "unknown": [], "detail": "检查中"}
    missing = [i for i, r in results if r["exists"] is False]
    unknown = [i for i, r in results if r["exists"] is None]
    status = "missing" if missing else "unknown" if unknown else "ok"
    detail = "; ".join(sorted({r["detail"] for _, r in results if r["detail"]}))
    return {"status": status, "missing": missing, "unknown": unknown, "detail": detail}
