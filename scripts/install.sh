#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_SRC="$ROOT/dist/FastLang.app"
APP_DST="/Applications/FastLang.app"
PLIST_PATH="$HOME/Library/LaunchAgents/com.fastlang.app.plist"
LABEL="com.fastlang.app"

echo "[0/4] Building FastLang.app..."
"$ROOT/scripts/bundle.sh"

echo "[1/4] Stopping any previous FastLang instance..."
pkill -x FastLang 2>/dev/null || true
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true

echo "[2/4] Installing FastLang.app -> $APP_DST"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

echo "[3/4] Installing LaunchAgent autostart -> $PLIST_PATH"
mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>${LABEL}</string>
    <key>ProgramArguments</key>
    <array>
        <string>${APP_DST}/Contents/MacOS/FastLang</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

echo "[4/4] Loading LaunchAgent and starting FastLang..."
launchctl bootstrap "gui/$(id -u)" "$PLIST_PATH" 2>/dev/null || open "$APP_DST"

echo ""
echo "FastLang installed and started!"
echo "First-run permission (only Accessibility, NO Screen Recording needed):"
echo "  System Settings -> Privacy & Security -> Accessibility -> enable FastLang"
