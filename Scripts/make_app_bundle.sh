#!/usr/bin/env bash
set -euo pipefail

# Build a minimal ad-hoc macOS .app bundle around the SwiftPM AIQuotaBar executable.
# The bundle is a local convenience wrapper; it is not a signed distribution artifact.
#
# Output: dist/AIQuotaBar.app
# Idempotent: re-running regenerates the bundle from scratch.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo "==> swift build -c release"
swift build -c release

BIN_DIR="$(swift build -c release --show-bin-path)"
BIN="$BIN_DIR/AIQuotaBar"
if [[ ! -x "$BIN" ]]; then
    BIN="$ROOT/.build/release/AIQuotaBar"
fi
if [[ ! -x "$BIN" ]]; then
    echo "error: AIQuotaBar binary not found (looked in $BIN_DIR and .build/release)" >&2
    exit 1
fi

APP="$ROOT/dist/AIQuotaBar.app"
echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/AIQuotaBar"
chmod +x "$APP/Contents/MacOS/AIQuotaBar"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>io.github.muzzybear54.aiquotabar</string>
    <key>CFBundleName</key>
    <string>AIQuotaBar</string>
    <key>CFBundleDisplayName</key>
    <string>AI Quotas</string>
    <key>CFBundleExecutable</key>
    <string>AIQuotaBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.0.0</string>
    <key>CFBundleVersion</key>
    <string>8</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 Ben Cohen</string>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
    echo "==> codesign --force --deep --sign - (ad-hoc)"
    if codesign --force --deep --sign - "$APP"; then
        echo "Ad-hoc signature applied."
    else
        echo "codesign was refused or failed; continuing with an unsigned bundle."
        echo "The app will still build and run locally, but a re-sign may be needed after edits."
    fi
else
    echo "codesign not available; continuing with an unsigned bundle."
fi

echo "==> bundle ready"
echo "App: $APP"
echo "Binary: $APP/Contents/MacOS/AIQuotaBar"
echo "Info.plist: $APP/Contents/Info.plist"
