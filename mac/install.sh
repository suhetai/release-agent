#!/bin/bash
# Build ReleasePanel.app and set it up to start at login, with an SSH tunnel to the release-agent server.
#
#   ./install.sh <ssh-target>                e.g. ./install.sh me@my-server  (or a Host alias from ~/.ssh/config)
#   ./install.sh <ssh-target> --with-tunnel  also keep an ssh -L tunnel up with a launch agent
#
# By default the tunnel is yours to run (any tunnel manager); the command is printed at the end.
# <ssh-target> is used to read the server's RA_TOKEN on the first install.
# Re-run any time to rebuild; it replaces the app and reloads the launch agent(s).
set -euo pipefail

TARGET="${1:?usage: ./install.sh <ssh-target> [--with-tunnel]}"
WITH_TUNNEL=0
[ "${2:-}" = "--with-tunnel" ] && WITH_TUNNEL=1
PORT=8791
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$HOME/Applications/ReleasePanel.app"
AGENTS="$HOME/Library/LaunchAgents"
CONF="$HOME/.config/release-panel"
UIDN="$(id -u)"

[ -f "$HERE/Resources/cat-open.png" ] || echo "warning: $HERE has no Resources/cat-open.png — this is an old copy of mac/"
echo "==> building"
# SwiftPM's module cache stores absolute paths: after mac/ moves, an old .build fails with
# "was compiled with module cache path ..." — start clean when the folder changed.
if [ -d "$HERE/.build" ] && [ "$(cat "$HERE/.build/.source-dir" 2>/dev/null)" != "$HERE" ]; then
  echo "    $HERE moved since the last build: clearing .build"
  rm -rf "$HERE/.build"
fi
(cd "$HERE" && swift build -c release)
echo "$HERE" > "$HERE/.build/.source-dir"
BIN="$(cd "$HERE" && swift build -c release --show-bin-path)/ReleasePanel"

echo "==> bundling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/ReleasePanel"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.release-panel</string>
  <key>CFBundleName</key><string>ReleasePanel</string>
  <key>CFBundleExecutable</key><string>ReleasePanel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
EOF
mkdir -p "$APP/Contents/Resources"
cp "$HERE"/Resources/*.png "$APP/Contents/Resources/"
codesign --force -s - "$APP" >/dev/null

echo "==> config ($CONF/config.json)"
mkdir -p "$CONF"
chmod 700 "$CONF"
if [ ! -f "$CONF/config.json" ]; then
  TOKEN="$(ssh "$TARGET" "grep '^RA_TOKEN=' ~/.config/release-agent/server.env | cut -d= -f2")"
  [ -n "$TOKEN" ] || { echo "could not read RA_TOKEN from $TARGET"; exit 1; }
  printf '{"url": "http://127.0.0.1:%s", "token": "%s"}\n' "$PORT" "$TOKEN" > "$CONF/config.json"
  chmod 600 "$CONF/config.json"
fi

echo "==> launch agents"
mkdir -p "$AGENTS"
if [ "$WITH_TUNNEL" = 1 ]; then
cat > "$AGENTS/local.release-panel.tunnel.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.release-panel.tunnel</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/ssh</string><string>-N</string>
    <string>-o</string><string>ExitOnForwardFailure=yes</string>
    <string>-o</string><string>ServerAliveInterval=20</string>
    <string>-o</string><string>ServerAliveCountMax=3</string>
    <string>-o</string><string>BatchMode=yes</string>
    <string>-L</string><string>127.0.0.1:$PORT:127.0.0.1:$PORT</string>
    <string>$TARGET</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardErrorPath</key><string>/tmp/release-panel-tunnel.log</string>
</dict></plist>
EOF
else
  # someone else runs the tunnel: drop ours, or the two would fight over the port
  launchctl bootout "gui/$UIDN/local.release-panel.tunnel" 2>/dev/null || true
  rm -f "$AGENTS/local.release-panel.tunnel.plist"
fi
cat > "$AGENTS/local.release-panel.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.release-panel</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/ReleasePanel</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardErrorPath</key><string>/tmp/release-panel.log</string>
</dict></plist>
EOF
# launch agents from older installs under another label (they would fight over the tunnel port)
for f in "$AGENTS"/*release-panel*.plist; do
  [ -e "$f" ] || continue
  l="$(basename "$f" .plist)"
  case "$l" in local.release-panel|local.release-panel.tunnel) continue ;; esac
  launchctl bootout "gui/$UIDN/$l" 2>/dev/null || true
  rm -f "$f"
done
LABELS="local.release-panel"
[ "$WITH_TUNNEL" = 1 ] && LABELS="local.release-panel.tunnel local.release-panel"
for l in $LABELS; do
  launchctl bootout "gui/$UIDN/$l" 2>/dev/null || true
  # bootout returns before the old job is gone; bootstrapping too early fails with "5: Input/output error"
  for _ in $(seq 1 40); do launchctl print "gui/$UIDN/$l" >/dev/null 2>&1 || break; sleep 0.25; done
  launchctl bootstrap "gui/$UIDN" "$AGENTS/$l.plist" 2>/dev/null || launchctl kickstart -k "gui/$UIDN/$l"
done

echo "==> done. Click the cat to open it, double-click to keep it open, drag it anywhere, right-click for the menu."
if [ "$WITH_TUNNEL" = 1 ]; then
  echo "    logs: /tmp/release-panel.log  /tmp/release-panel-tunnel.log"
else
  echo "    log: /tmp/release-panel.log"
  echo "    the panel talks to http://127.0.0.1:$PORT — keep this tunnel up with your tunnel manager:"
  echo "      ssh -N -o ExitOnForwardFailure=yes -o ServerAliveInterval=20 -o ServerAliveCountMax=3 -L 127.0.0.1:$PORT:127.0.0.1:$PORT $TARGET"
fi
