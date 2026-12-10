"""Paths, secrets and services.yaml."""
import os
import re
from dataclasses import dataclass, field
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
CONF_DIR = Path(os.environ.get("RA_CONF_DIR", "~/.config/release-agent")).expanduser()
DATA_DIR = Path(os.environ.get("RA_DATA_DIR", "~/.local/share/release-agent")).expanduser()
SERVICES = Path(os.environ.get("RA_SERVICES", ROOT / "services.yaml"))


def load_env():
    """Read every *.env in CONF_DIR (KEY=VALUE lines) into a dict; real env vars win."""
    env = {}
    if CONF_DIR.is_dir():
        for f in sorted(CONF_DIR.glob("*.env")):
            for line in f.read_text().splitlines():
                line = line.strip()
                if line and not line.startswith("#") and "=" in line:
                    k, v = line.split("=", 1)
                    v = v.strip().strip('"').strip("'")
                    if v:  # a blank `KEY=` (e.g. a failed `$(...)`) must not wipe an earlier value
                        env[k.strip()] = v
    env.update({k: v for k, v in os.environ.items() if k.startswith(("AI_", "LINEAR_", "ARGOCD_", "RA_"))})
    return env


@dataclass
class Target:
    file: str
    match: str
    within: str | None = None


@dataclass
class App:
    name: str
    desc: str
    repo: str
    tag_pattern: str
    images: list
    targets: list = field(default_factory=list)

    def valid_tag(self, tag):
        return re.match(self.tag_pattern, tag) is not None


@dataclass
class Services:
    repos: dict
    apps: dict
    unmanaged: str = ""
    argo_selector: str = ""                              # label selector for `argocd app list`; "" = all apps
    title_aliases: list = field(default_factory=list)    # [(regex, app)] for the no-AI fallback
    companions: list = field(default_factory=list)       # [{app, with, mention, when}]


def load_services(path=SERVICES):
    if not Path(path).exists():
        raise SystemExit(f"{path} not found: copy services.example.yaml to services.yaml and describe your apps")
    raw = yaml.safe_load(Path(path).read_text())
    apps = {}
    for name, a in raw["apps"].items():
        apps[name] = App(name=name, desc=a.get("desc", ""), repo=a["repo"], tag_pattern=a["tag_pattern"],
                         images=a.get("images", []), targets=[Target(**t) for t in a["targets"]])
    tf = raw.get("title_fallback") or {}
    return Services(repos=raw["repos"], apps=apps, unmanaged=raw.get("unmanaged", ""),
                    argo_selector=raw.get("argo_selector", ""),
                    title_aliases=[tuple(x) for x in tf.get("aliases") or []],
                    companions=tf.get("companions") or [])


def version_key(tag):
    """Order tags like 3.18.1 < 3.18.1-fix.1 < 3.18.2 and d2.74.1 < d2.75.0. Unknown shapes sort first."""
    m = re.match(r"^[a-zA-Z]*(\d+(?:\.\d+)*)(?:-(.+))?$", tag or "")
    if not m:
        return ((), 0, "")
    nums = tuple(int(x) for x in m.group(1).split("."))
    return (nums, 1 if m.group(2) else 0, m.group(2) or "")
