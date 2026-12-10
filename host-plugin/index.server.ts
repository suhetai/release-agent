import { spawn, type ChildProcess } from "node:child_process";
import { mkdirSync, openSync } from "node:fs";
import { join } from "node:path";

// Plugin bundles get no usable import.meta.url: the checkout is expected at ~/release-agent (a symlink is fine)
// unless RELEASE_AGENT_ROOT says otherwise.
const HOME = process.env.HOME ?? "";
const ROOT = process.env.RELEASE_AGENT_ROOT ?? join(HOME, "release-agent");
const DATA = join(HOME, ".local/share/release-agent");

export default function contribute() {
  let child: ChildProcess | null = null;
  let stopped = false;
  let backoff = 1000;
  let timer: ReturnType<typeof setTimeout> | null = null;

  const start = () => {
    if (stopped) return;
    mkdirSync(DATA, { recursive: true });
    const out = openSync(join(DATA, "server.log"), "a");
    const startedAt = Date.now();
    child = spawn("python3", [join(ROOT, "ra"), "serve"], {
      cwd: ROOT,
      // argocd lives in ~/.local/bin; git + gh come from the normal PATH.
      env: {
        PATH: `${join(HOME, ".local/bin")}:${process.env.PATH ?? "/usr/local/bin:/usr/bin:/bin"}`,
        HOME,
        LANG: process.env.LANG ?? "C.UTF-8",
        PYTHONUNBUFFERED: "1",
      },
      stdio: ["ignore", out, out],
    });
    console.log(`[release-agent-host] started pid ${child.pid}`);
    child.on("exit", (code, signal) => {
      child = null;
      if (stopped) return;
      backoff = Date.now() - startedAt > 60_000 ? 1000 : Math.min(backoff * 2, 60_000);
      console.warn(`[release-agent-host] exited (${signal ?? code}); restarting in ${backoff / 1000} s`);
      timer = setTimeout(start, backoff);
    });
  };
  start();

  return () => {
    stopped = true;
    if (timer) clearTimeout(timer);
    child?.kill("SIGTERM");
  };
}
