#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="T3 Notch"
EXEC_NAME="T3Notch"
BUNDLE_ID="dev.t3notch.app"
VERSION="${VERSION:-0.3.20}"
DIST_DIR="$ROOT/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

# macOS 27 Command Line Tools ship SwiftUI headers referencing SwiftUIMacros (Xcode-only plugin).
# Fall back to MacOSX26.sdk when building with CLT only and no explicit SDKROOT is set.
if [ -z "${SDKROOT:-}" ] && [ "$(xcode-select -p 2>/dev/null || true)" = "/Library/Developer/CommandLineTools" ]; then
  if [ -d "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk" ]; then
    export SDKROOT="/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
  fi
fi

echo "==> Building release ($EXEC_NAME)..."
swift build -c release --arch arm64

BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/$EXEC_NAME"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"

ICONSET="$DIST_DIR/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"

swift -e '
import AppKit

func drawIcon(size: Int, to path: String) throws {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(size)
    let inset = s * 0.08
    let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let bg = NSBezierPath(roundedRect: rect, xRadius: s * 0.22, yRadius: s * 0.22)
    NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0).setFill()
    bg.fill()

    NSColor(calibratedWhite: 1.0, alpha: 0.14).setStroke()
    bg.lineWidth = max(1.0, s * 0.015)
    bg.stroke()

    // notch silhouette
    let nw = s * 0.48
    let nh = s * 0.14
    let notchRect = NSRect(x: (s - nw) * 0.5, y: rect.maxY - nh, width: nw, height: nh)
    let notchPath = NSBezierPath(roundedRect: notchRect, xRadius: s * 0.05, yRadius: s * 0.05)
    NSColor.black.setFill()
    notchPath.fill()

    // Niebieski circle-dashed z T3 Code w centrum
    NSColor(calibratedRed: 0.376, green: 0.647, blue: 0.980, alpha: 1.0).setStroke()
    let center = NSPoint(x: s * 0.5, y: s * 0.46)
    let radius = s * 0.22
    for idx in 0..<8 {
        let start = CGFloat(idx) * 45.0 - 11.0
        let arc = NSBezierPath()
        arc.lineWidth = max(1.5, s * 0.048)
        arc.lineCapStyle = .round
        arc.appendArc(withCenter: center, radius: radius, startAngle: start, endAngle: start + 22.0)
        arc.stroke()
    }

    NSGraphicsContext.restoreGraphicsState()
    if let png = rep.representation(using: .png, properties: [:]) {
        try png.write(to: URL(fileURLWithPath: path))
    }
}

let dir = CommandLine.arguments[1]
let sizes = [16, 32, 128, 256, 512]
for sz in sizes {
    try drawIcon(size: sz, to: "\(dir)/icon_\(sz)x\(sz).png")
    try drawIcon(size: sz * 2, to: "\(dir)/icon_\(sz)x\(sz)@2x.png")
}
' "$ICONSET"

iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$EXEC_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

# Keep debug paths in SwiftPM's build products, out of the signed distribution copy.
xcrun strip -S -no_code_signature_warning "$APP_BUNDLE/Contents/MacOS/$EXEC_NAME"
codesign --force --deep --sign - "$APP_BUNDLE"
echo "==> Done: $APP_BUNDLE"
