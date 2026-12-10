"""Ask the AI endpoint which apps and image tags an issue releases, then check the answer against the issue text."""
import json
import re
import time
import urllib.request

DEFAULT_MODELS = []  # set AI_MODELS=model[,fallback] in ~/.config/release-agent/ai.env

SYSTEM = """你是发版助手。读一张 Linear 发版 issue（标题、正文、评论），找出这次要发布到生产的应用和镜像 tag。

只输出一个 JSON 对象：
{
  "is_release": true/false,        // 这张 issue 是不是要发版（或回滚）；运维确认、测试单、需求讨论等为 false
  "rollback": true/false,          // 是否是回滚到旧版本
  "releases": [                    // 按 issue 里的发布顺序排列（如「worker → API → www」）
    {"app": "<应用名>", "tag": "<新 tag>", "evidence": "<issue 原文里含这个 tag 的一小段，逐字复制>"}
  ],
  "ignored": ["<issue 要发、但不在应用列表里的东西，如 后台 / 小程序>"],
  "notes": "<运维发布时需要注意的事，如「只需发 Business Worker」「上线后人工启动迁移」「先发 worker 再发 API」；没有就空串>"
}

规则：
- app 只能从下面的应用列表里选，按每个应用的说明判断 issue 里的叫法。
- tag 是这次要上线的新版本；忽略基线版本、当前线上版本、回滚参考版本、PR 号、commit、构建 run 号、提测单号。
- 评论里如果改了版本号或改了要发的应用，以最新的为准。
- 只列这张 issue 自己负责发布的版本。作为前置或后续依赖提到、由另一张 issue 负责的版本（通常附有另一张 issue 的链接或编号，如「先发 API 3.19.0（ABC-123）」）、或者已经完成的版本，不要列入 releases，写进 notes 提醒发布顺序。
- 评论里如果取消了发版（如「不发了」「撤回」），is_release 为 false、releases 为空。
- 看不出版本号的应用不要列；拿不准就写进 notes。

应用列表：
{apps}
不在本工具管理范围的东西：{unmanaged}
"""


def build_system(services, live_tags=None):
    rows = []
    for a in services.apps.values():
        cur = f"（当前 {live_tags[a.name]}）" if live_tags and live_tags.get(a.name) else ""
        rows.append(f"- {a.name}: {a.desc}{cur}")
    return SYSTEM.replace("{apps}", "\n".join(rows)).replace("{unmanaged}", services.unmanaged or "无")


def _call(base, key, model, system, text, timeout=90):
    body = {"model": model, "temperature": 0, "response_format": {"type": "json_object"},
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": text}]}
    if model.startswith("qwen"):
        body["enable_thinking"] = False
    req = urllib.request.Request(base.rstrip("/") + "/chat/completions", data=json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        out = json.load(r)["choices"][0]["message"]["content"]
    return json.loads(out[out.find("{"): out.rfind("}") + 1])


def _norm(s):
    return re.sub(r"\s+", " ", s or "").strip()


def validate(raw, services, text):
    """Keep only releases that name a known app with a well-formed tag that literally appears in the issue.
    Returns (releases, problems)."""
    flat = _norm(text)
    releases, problems, seen = [], [], set()
    for r in raw.get("releases") or []:
        app, tag, ev = r.get("app"), str(r.get("tag") or "").strip(), r.get("evidence") or ""
        a = services.apps.get(app)
        if not a:
            problems.append(f"AI 给了未知应用 {app!r}")
            continue
        if not a.valid_tag(tag):
            problems.append(f"{app}: tag {tag!r} 格式不对")
            continue
        if not re.search(r"(?<![\w.])" + re.escape(tag) + r"(?![\w])", text):
            problems.append(f"{app}: tag {tag} 不在 issue 原文里")
            continue
        if (app, tag) in seen:
            continue
        seen.add((app, tag))
        releases.append({"app": app, "tag": tag, "evidence": ev,
                         "evidence_ok": bool(ev) and _norm(ev) in flat and tag in ev})
    apps = [r["app"] for r in releases]
    for dup in {x for x in apps if apps.count(x) > 1}:
        problems.append(f"{dup} 出现了多个 tag，请确认")
    return releases, problems


def extract(env, services, text, live_tags=None, models=None):
    models = models or [m for m in env.get("AI_MODELS", "").split(",") if m] or DEFAULT_MODELS
    system = build_system(services, live_tags)
    errors = []
    for model in models:
        t = time.time()
        try:
            raw = _call(env["AI_BASE_URL"], env["AI_API_KEY"], model, system, text)
        except Exception as e:  # network, HTTP, JSON: try the next model
            errors.append(f"{model}: {str(e)[:200]}")
            continue
        releases, problems = validate(raw, services, text)
        return {"model": model, "seconds": round(time.time() - t, 1), "is_release": bool(raw.get("is_release")),
                "rollback": bool(raw.get("rollback")), "releases": releases, "ignored": raw.get("ignored") or [],
                "notes": raw.get("notes") or "", "problems": problems, "errors": errors}
    fb = title_fallback(services, text)
    fb.update({"model": None, "errors": errors,
               "problems": ["AI 不可用，按标题规则提取，请人工核对"] + fb["problems"]})
    return fb


# Used only when every model fails. Release titles look like "api 3.24.1 发版（只发 API）";
# services.yaml title_fallback maps the word before the version to an app.


def title_fallback(services, text):
    title = text.splitlines()[0].lstrip("# ") if text else ""
    title = re.sub(r"[（(][^）)]*一起[^）)]*[）)]", "", title)  # "（与 api 3.24.0 一起上）" names another issue's release
    low = title.lower()
    releases, problems = [], []
    for m in re.finditer(r"([A-Za-z][\w-]*(?:\s+(?:api|worker|后端))?)\s*(?:回滚到\s*)?([A-Za-z]?\d+\.\d+\.\d+(?:-[\w.]+)?)", title):
        word, tag = m.group(1).lower(), m.group(2)
        for rx, app in services.title_aliases:
            if re.search(rx, word, re.I) and app in services.apps and services.apps[app].valid_tag(tag):
                releases.append({"app": app, "tag": tag, "evidence": m.group(0), "evidence_ok": True})
                break
    for c in services.companions:
        base = next((r for r in releases if r["app"] == c["with"]), None)
        if not base or c["app"] not in services.apps or not re.search(c.get("mention") or c["when"], low):
            continue
        if re.search(c["when"], low):
            releases.append({**base, "app": c["app"]})
        else:
            problems.append(f"标题提到 {c.get('mention')}，没判断出要不要发 {c['app']}")
    return {"is_release": bool(releases), "rollback": "回滚" in title, "releases": releases,
            "ignored": [], "notes": "", "seconds": 0, "problems": problems}
