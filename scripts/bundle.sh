#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="FastLang"
BUNDLE_ID="com.fastlang.app"
VERSION="$(awk -F'"' '/^version =/{print $2; exit}' Cargo.toml)"
DIST_DIR="$ROOT/dist"
APP_DIR="$DIST_DIR/${APP_NAME}.app"
CONTENTS="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

echo "[1/4] Building Rust + native macOS release binary..."
cargo build --release

echo "[2/4] Assembling ${APP_NAME}.app bundle (v${VERSION})..."
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"
cp "$ROOT/target/release/fastlang" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cat > "$CONTENTS/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "[3/4] Generating crisp native AppIcon.icns..."
ICONSET_DIR="$DIST_DIR/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit
import Foundation

let outDir = CommandLine.arguments[1]

func renderIcon(px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)

    let pad = s * 0.08
    let bgRect = CGRect(x: pad, y: pad, width: s - pad * 2, height: s - pad * 2)
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: s * 0.21, yRadius: s * 0.21)
    let grad = NSGradient(colors: [
        NSColor(srgbRed: 0.09, green: 0.14, blue: 0.22, alpha: 1.0),
        NSColor(srgbRed: 0.05, green: 0.08, blue: 0.13, alpha: 1.0),
    ])!
    grad.draw(in: bgPath, angle: -90)

    NSColor(white: 1.0, alpha: 0.15).setStroke()
    bgPath.lineWidth = max(1.0, s * 0.014)
    bgPath.stroke()

    // Crisp keycap pill with lightning-emerald accent
    let keyRect = CGRect(x: s * 0.20, y: s * 0.24, width: s * 0.60, height: s * 0.52)
    let keyPath = NSBezierPath(roundedRect: keyRect, xRadius: s * 0.12, yRadius: s * 0.12)
    let keyGrad = NSGradient(colors: [
        NSColor(srgbRed: 0.12, green: 0.78, blue: 0.58, alpha: 1.0),
        NSColor(srgbRed: 0.07, green: 0.58, blue: 0.48, alpha: 1.0),
    ])!
    keyGrad.draw(in: keyPath, angle: -90)

    NSColor(white: 1.0, alpha: 0.45).setStroke()
    keyPath.lineWidth = max(1.0, s * 0.016)
    keyPath.stroke()

    let label: NSString = "A/Я"
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: s * 0.24, weight: .heavy),
        .foregroundColor: NSColor.white,
    ]
    let sz = label.size(withAttributes: attrs)
    label.draw(at: NSPoint(x: (s - sz.width) * 0.5, y: (s - sz.height) * 0.5), withAttributes: attrs)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
] {
    try! renderIcon(px: px).write(to: URL(fileURLWithPath: "\(outDir)/\(name)"))
}
SWIFT

iconutil -c icns "$ICONSET_DIR" -o "$RES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "[4/4] Signing ${APP_NAME}.app..."
SIGN_ID="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

BIN_SIZE="$(ls -lh "$MACOS_DIR/$APP_NAME" | awk '{print $5}')"
echo ""
echo "Done: $APP_DIR (binary: $BIN_SIZE)"
echo "Linked frameworks audit:"
otool -L "$MACOS_DIR/$APP_NAME" | sed 's/^/  /'
