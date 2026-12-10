"""Build docs/intro.html (README picture) from the panel's cat art; render with any headless browser at 1600x900.
Sample data only."""
from pathlib import Path

HERE = Path(__file__).resolve().parent
ART = HERE.parent / "mac" / "Resources"
s = 480 / 734
TOP, BOT, H = 260 * s, 178 * s, 760

CSS = """
*{box-sizing:border-box} body{margin:0;width:1600px;height:900px;background:linear-gradient(135deg,#f6efe4,#efe4d6);font-family:-apple-system,"PingFang SC","Noto Sans CJK SC",sans-serif;color:#222;position:relative;overflow:hidden}
.menubar{position:absolute;left:0;right:0;top:0;height:30px;background:rgba(255,255,255,.65);border-bottom:1px solid #0001;font-size:13px;display:flex;align-items:center;padding:0 16px;gap:18px;color:#333}
h1{position:absolute;left:70px;top:95px;margin:0;font-size:54px;letter-spacing:.5px} h1 small{display:block;font-size:21px;font-weight:500;color:#7b5d58;margin-top:10px;letter-spacing:0}
.steps{position:absolute;left:70px;top:265px;width:520px;margin:0;padding:0;list-style:none}
.steps li{display:flex;gap:14px;align-items:flex-start;margin-bottom:20px;font-size:18px;line-height:1.45}
.steps b{flex:none;width:34px;height:34px;border-radius:50%;background:#a83b59;color:#fff;display:flex;align-items:center;justify-content:center;font-size:16px}
.steps span em{font-style:normal;color:#8a6f6a;font-size:14.5px;display:block}
.closed{position:absolute;left:640px;top:2px;width:124px}.closed img{width:124px;display:block;filter:drop-shadow(0 3px 4px #0003)}
.badge{position:absolute;right:-2px;top:2px;background:#d97806;color:#fff;border:1.5px solid #fff;border-radius:9px;font:bold 10px sans-serif;min-width:17px;height:17px;display:flex;align-items:center;justify-content:center}
.lbl{position:absolute;font-size:14px;color:#7b5d58;text-align:center;line-height:1.5}
.arrow{position:absolute;font-size:46px;color:#a83b59;opacity:.55}
.open{position:absolute;left:1030px;top:0;width:480px;height:@H@px;border-style:solid;border-width:@TOP@px 0 @BOT@px 0;border-image:url(@OPEN@) 260 0 178 0 fill / @TOP@px 0 @BOT@px 0 stretch;filter:drop-shadow(0 6px 10px #0004)}
.inner{position:absolute;left:30px;right:30px;top:2px}
.hdr{height:30px;display:flex;align-items:center;gap:8px;padding:0 12px;color:#fff;text-shadow:0 1px 1px #0005}.hdr b{font-size:14px}.hdr i{font-style:normal;font-size:11px;opacity:.8}.hdr u{margin-left:auto;text-decoration:none;font-size:13px}
.card{background:#fff;border-radius:8px;padding:11px 12px;margin-top:9px;font-size:12px;box-shadow:0 0 0 1px #0001}
.id{color:#2860d0;font-weight:600}.t{font-weight:600;font-size:13px;margin:4px 0 6px}
.note{background:#fff6d6;border-radius:5px;padding:5px 7px;font-size:11px;margin-bottom:7px}
.row{display:flex;align-items:center;gap:6px;font-family:ui-monospace,Menlo,monospace}.row .v{margin-left:auto;color:#777}.row .n{color:#1e8c45;font-weight:700}
.chip{font:600 10px sans-serif;padding:1px 5px;border-radius:9px}.o{color:#d97806;background:#d9780622}.b{color:#2860d0;background:#2860d022}
.sub{font-size:10px;color:#777;margin:2px 0 6px}.ok{color:#1e8c45}
.sec{font-size:11px;font-weight:700;color:#777;margin:7px 0 4px}
.dl{font:11px ui-monospace,Menlo,monospace;padding:1px 6px}.m{color:#c72929;background:#c7292914}.p{color:#1e8c45;background:#1e8c4514}
.btns{display:flex;justify-content:flex-end;margin-top:7px}.btn{background:#2860d0;color:#fff;border-radius:6px;padding:4px 12px;font-weight:600}
.hold{background:linear-gradient(90deg,#1e8c45 55%,#2860d0 55%)}
.res{display:flex;font:11px ui-monospace,Menlo,monospace;gap:6px;align-items:center;margin:2px 0}.res span:last-child{margin-left:auto;color:#777}
.dot{width:6px;height:6px;border-radius:50%;background:#1e8c45}
"""
for k, v in {"@H@": H, "@TOP@": f"{TOP:.1f}", "@BOT@": f"{BOT:.1f}", "@OPEN@": (ART / "cat-open.png").as_uri()}.items():
    CSS = CSS.replace(k, str(v))

BODY = f"""
<div class="menubar"><b>Finder</b><span>File</span><span>Edit</span><span>View</span><span style="margin-left:auto">Wed 10:24</span></div>
<h1>release-agent<small>发版猫：Linear 发版 issue → 改 GitOps tag → Argo 同步</small></h1>
<ul class="steps">
<li><b>1</b><span>开发在 Linear 建发版 issue 并指派给你<em>每 30 秒拉取一次，一张 issue 可以发多个应用</em></span></li>
<li><b>2</b><span>AI 读 issue，提取应用和 image tag<em>依据要能在原文找到；AI 挂了按标题规则兜底</em></span></li>
<li><b>3</b><span>自动改 GitOps 仓库里的 tag 行，只显示变更行<em>确认后推送；远端变了就拒绝，重新确认</em></span></li>
<li><b>4</b><span>显示 Argo diff，镜像以外的变更单独标出<em>按住 1 秒同步；diff 变了就拒绝</em></span></li>
<li><b>5</b><span>盯 rollout 到 Healthy，镜像不存在不让发<em>猫头贴在屏幕顶边，有任务时自动张嘴</em></span></li>
</ul>
<div class="closed"><img src="{(ART / 'cat-closed.png').as_uri()}"><div class="badge">2</div></div>
<div class="lbl" style="left:595px;top:72px;width:215px">闭嘴：贴在屏幕顶边<br>左右拖动 · 角标 = 待发任务</div>
<div class="arrow" style="left:880px;top:170px">➜</div>
<div class="lbl" style="left:830px;top:240px;width:170px">点猫头张嘴<br>发版任务在嘴里</div>
<div class="open"><div class="inner">
<div class="hdr"><b>发版</b><i>同步于 3 秒前</i><u>↻ &nbsp;⌃</u></div>
<div class="card"><span class="id">ABC-42</span><div class="t">api 2.4.0 发版：支付回调修复（先发 API 再发 web）</div>
<div class="note">先发 API 2.4.0，确认 rollout 成功后再发 web 3.1.0（ABC-43）。无 migration。</div>
<div class="row"><span class="chip o">待推送</span>api-prod<span class="v">2.3.1 →</span><span class="n">2.4.0</span></div>
<div class="sub"><span class="ok">■ 镜像都在</span> · 依据：`api`: `2.4.0`</div>
<div class="sec">① Git 改动</div><div class="sub" style="margin:0 0 2px">app-deploy/api/prod/release-values.yaml:9</div>
<div class="dl m">-  tag: &amp;release "2.3.1"</div><div class="dl p">+  tag: &amp;release "2.4.0"</div>
<div class="btns"><span class="btn">确认推送 ⌘↩</span></div></div>
<div class="card"><span class="id">ABC-43</span><div class="t">web 3.1.0 发版（仅 web）</div>
<div class="row"><span class="chip b">待同步</span>web-prod<span class="v">3.0.2 →</span><span class="n">3.1.0</span></div>
<div class="sub"><span class="ok">■ 镜像都在</span></div>
<div class="sec">② Argo · web-prod &nbsp;<span style="font-weight:400">OutOfSync · Healthy</span></div>
<div class="res"><span class="dot"></span>Deployment/web<span>3.0.2→3.1.0</span></div>
<div class="res"><span class="dot"></span>Deployment/web-ssr<span>3.0.2→3.1.0</span></div>
<div class="btns"><span class="btn hold">按住同步</span></div></div>
</div></div>
"""
(HERE / "intro.html").write_text(f"<html><head><meta charset='utf-8'><style>{CSS}</style></head><body>{BODY}</body></html>")
print(HERE / "intro.html")
