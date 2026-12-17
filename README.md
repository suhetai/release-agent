# release-agent · 发版猫

![intro](docs/intro.png)

现如今，很多运维工作都是交给claude，Devops工程师大部份的工作时间都是在某个AI的Harness中聊天！为了不让“发版”这个事情分散我们的注意力，发版猫把一些繁琐手工操作给省略，最大程度的减轻运维人员的心智。

在我的case中：我的发版流程是：开发提linear issue并assign运维 -> 运维看issue拿到目标image tag -> 运维确定镜像打包完成->运维改giops仓库 -> 运维打开argocd WEB（有时候还要重新过登录）-> 找到目标应用 -> Sync....
有了发版猫后：
运维人员无需跳转到linear页面，确定镜像页面，gitops仓库页面和argocd页面！发版任务来了发版猫会张开他的嘴巴，你只需要点点按钮通过审批即可完成发版，不在需要从你的工作窗口中抽离一大部份时间去处理这个重复的发版事情！
 
发版猫会做这些事：开发在 Linear 上建一张发版 issue 指派给你。release-agent 读这张 issue，找出要发哪些应用、用哪个镜像 tag，去 GitOps 仓库里改好 tag。你在 Mac 屏幕顶边的猫嘴里确认 diff、推送、看 Argo diff、按住同步，然后等它盯着 rollout 到 Healthy。

```
Linear ──30s 轮询──▶ ra serve（服务端，127.0.0.1:8791）
                     ├─ extract   OpenAI 兼容的 AI endpoint 提取 {应用, tag, 原文依据}；AI 不可用时按标题规则兜底
                     ├─ gitops    自己的 clone，按 services.yaml 的定位规则只改 tag 那一行，确认后 commit + push
                     ├─ registry  推送 / 同步前确认每个镜像 tag 都已构建（Harbor 风格的 registry）
                     ├─ argo      argocd CLI：refresh → diff → sync → 盯 rollout
                     └─ SQLite    任务状态 + 审计记录
                            ▲ SSE + POST（ssh -L 8791）
Mac 顶边的猫 mac/ ─────────┘   只负责显示和确认，凭据都留在服务端
```

## 为什么放心

- **只改一行**：每个应用的 tag 位置写在 `services.yaml` 里，定位规则必须恰好命中一行（`ra check` 自检），只替换 tag 那几个字符，注释、YAML 锚点、引号都不动。
- **AI 只出主意**：AI 给出的 tag 必须原样出现在 issue 里、格式对得上，否则卡片变成"需要你确认"，可以手动改。
- **确认什么就发什么**：
  - 推送前在最新的 `origin/main` 上重新算改动，和你看过的不一致就拒绝，给出新的改动让你重新确认。
  - 同步前重新算 Argo diff，和你看过的不一致也拒绝。镜像以外的变化（新建、删除、副本数、其他字段）单独标出，要勾选"已看过"才能按住同步。
- **镜像不存在不让发**：每次轮询都检查，构建完成后自动解锁。
- **版本比线上旧不改**：除非 AI 判断这是回滚。
- **审计**：每次推送、同步都记下 diff、SHA 和结果。

## 服务端

需要 Python 3.10+、PyYAML、`git`、`gh`（推送用它的凭据）、`argocd` CLI（已登录）。

```bash
git clone https://github.com/suhetai/release-agent ~/release-agent && cd ~/release-agent
cp services.example.yaml services.yaml       # 描述你的应用：仓库、tag 所在的行、镜像、issue 里的叫法
./ra check                                    # 每条定位规则都恰好命中一行
./ra serve                                    # 127.0.0.1:8791
```

凭据放在 `~/.config/release-agent/*.env`（`KEY=VALUE`，建议 `chmod 600`）：

| 文件 | 内容 |
|---|---|
| `ai.env` | `AI_BASE_URL`（OpenAI 兼容，到 `/v1`）、`AI_API_KEY`、`AI_MODELS=模型[,备用模型]` |
| `linear.env` | `LINEAR_API_KEY`（Personal API key） |
| `server.env` | `RA_TOKEN`：悬浮窗和 CLI 访问服务端用的随机串；`RA_LINEAR_COMMENT=1` 发布完回写 Linear 评论 |
| `argo.env` | 可选：`ARGOCD_SERVER` + `ARGOCD_AUTH_TOKEN`（专用账号的长效 token，不填就用 `argocd login` 的会话）；Argo 前面有 Cloudflare Access 时填 `ARGOCD_CF_ID`、`ARGOCD_CF_SECRET` |
| `registry.env` | 可选：`REGISTRY_<host>=<user>:<password>`（只读账号），不填就不检查镜像 |

`host-plugin/` 是一个 Paseo 插件，在没有 systemd 的机器上常驻运行 `ra serve`，挂了自动拉起。用 systemd、supervisor 等也一样。

### 命令行

```bash
./ra ls                     # 当前任务
./ra show ABC-123           # 提取结果、Git 改动、Argo diff、同步状态
./ra push ABC-123 [api-prod]  # 推送 Git 改动（会先问）；带应用名只推这几个
./ra sync ABC-123 api-prod  # 看 Argo diff 后同步（会先问）
./ra fix ABC-123 api-prod=2.4.1   # 手动纠正 AI 的结果；--clear 撤销
./ra extract ABC-123        # 只跑一遍提取，不经过服务端
```

## Mac 悬浮窗

Swift + AppKit，macOS 13+。在 Mac 上：

```bash
cd mac && ./install.sh me@my-server   # 编译、装到 ~/Applications、登录自启；最后打印要保持的 ssh -L 隧道命令
# 没有自己的隧道管理工具就加 --with-tunnel，用 launchd 守护一条 ssh -L 隧道
```

- **闭嘴**：猫头可以拖到屏幕任意位置、别的显示器上；拖到离顶边很近时会吸附到顶边（并避开刘海）。嘴巴往下张开，下面放不下时整只猫先往上挪。耳朵旁的角标：橙色数字 = 待发任务，蓝色 ↻ = 同步中，红色 ! = 出错；连不上服务端时猫睡着了（变灰）。
- **张嘴**：单击猫头张嘴，鼠标移开猫就闭上；双击猫头张嘴并保持（标题旁显示图钉），要手动闭嘴。来了新任务时也会自动张嘴，鼠标进来过再离开才闭上。卡片在嘴里滚动：① Git 改动（只显示 tag 那一行）→ 确认推送（⌘↩）；② Argo diff → 按住 1 秒同步；③ rollout 进度。
- **镜像好了会喊你**：之前"镜像不存在"的应用构建完成后，猫会打一声呼噜、跳一下，冒出气泡"镜像好了，喵～"并列出是哪个应用、哪张单（单号可点，在 Linear 打开）。点气泡其他地方张嘴，点 × 关掉；张着嘴时只有呼噜声（列表里已经变绿）。
- 单击猫头、按 Esc 或点 ⌃ 闭嘴；右键菜单有刷新、换猫和退出。

有两只猫可以换：奶油猫和黑猫，张嘴后标题栏里点调色盘图标（刷新按钮左边）切换，会记住选择。猫的图片在 `mac/Resources/`（`<主题>-open/-closed/-fangs.png`），每只猫的切分位置写在 `CatViews.swift` 的 `CatTheme` 里。张嘴的猫横着切成五段：头和下巴尖固定，中间的上唇、喉咙、舌头从 0 拉开（弹簧动画），所以张嘴过程中轮廓线始终连贯；喉咙随任务多少变长变短。任务列表铺满整个嘴巴，`-fangs.png` 里的尖牙盖在列表上面。
