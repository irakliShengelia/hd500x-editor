#!/bin/bash
# Builds "HD500X Editor.app" in ./build.
# Signed ad-hoc (for this Mac) unless DEVELOPER_ID names a Developer ID Application identity.
# The version comes from the VERSION file; BUILD_NUMBER and BUNDLE_ID can be set too.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
BUNDLE_ID="${BUNDLE_ID:-local.hd500x-editor}"
SIGN_ID="${DEVELOPER_ID:--}"
COPYRIGHT="© 2026 irakliShengelia. Free software under the GNU GPL v3."

swift build -c release --product HD500XEditor
swift build -c release --product hd500x-mcp

APP="build/HD500X Editor.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/HD500XEditor "$APP/Contents/MacOS/HD500X Editor"
# The MCP relay AI agents' apps launch; it talks to the running editor.
cp .build/release/hd500x-mcp "$APP/Contents/MacOS/hd500x-mcp"
# The icon is drawn by scripts/make-icon.swift (original artwork); redraw it if it's missing.
[ -f Resources/AppIcon.icns ] || swift scripts/make-icon.swift >/dev/null
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>HD500X Editor</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>local.hd500x-editor.preset</string>
            <key>UTTypeDescription</key><string>POD HD500X preset (copied in HD500X Editor)</string>
            <key>UTTypeConformsTo</key><array><string>public.data</string></array>
        </dict>
    </array>
    <key>NSHumanReadableCopyright</key><string>$COPYRIGHT</string>
    <key>CFBundleDisplayName</key><string>HD500X Editor</string>
    <key>CFBundleExecutable</key><string>HD500X Editor</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Hardened runtime, as notarization requires. USB access needs no entitlement outside the sandbox.
sign() {
    if [ "$SIGN_ID" = "-" ]; then
        codesign --force --options runtime --sign - "$1" >/dev/null
    else
        codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$1" >/dev/null
    fi
}
sign "$APP/Contents/MacOS/hd500x-mcp"
sign "$APP"
echo "$PWD/$APP"
