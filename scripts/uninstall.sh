#!/usr/bin/env bash
set -euo pipefail

APP_DST="/Applications/FastLang.app"
PLIST_PATH="$HOME/Library/LaunchAgents/com.fastlang.app.plist"
LABEL="com.fastlang.app"

echo "Stopping FastLang..."
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x FastLang 2>/dev/null || true
# Restore Caps Lock HID mapping if Caps Lock mode was active
hidutil property --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true

echo "Removing LaunchAgent and /Applications/FastLang.app..."
rm -f "$PLIST_PATH"
rm -rf "$APP_DST"

echo "Done. Config (if any) kept at ~/Library/Application Support/FastLang/config.json"
