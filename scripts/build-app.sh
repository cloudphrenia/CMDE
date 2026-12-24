#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="CMDE"
BUNDLE_DIR="$ROOT_DIR/build/${APP_NAME}.app"
ICONSET_DIR="/tmp/cmde-AppIcon.iconset"
CACHE_DIR="/tmp/cmde-cache"
TMP_DIR="/tmp/cmde-tmp"

mkdir -p "$CACHE_DIR" "$TMP_DIR" "$ROOT_DIR/build"

export TMPDIR="$TMP_DIR"
export CLANG_MODULE_CACHE_PATH="$CACHE_DIR"
export SWIFTPM_MODULECACHE_OVERRIDE="$CACHE_DIR"

echo "==> Building Universal 2 (arm64 + x86_64) release binaries (macOS 12.0+ Monterey)..."
cd "$ROOT_DIR"
swift build \
    --disable-sandbox \
    --scratch-path "$ROOT_DIR/.build" \
    --cache-path "$CACHE_DIR" \
    -c release \
    --arch arm64 \
    --arch x86_64

BIN_DIR="$ROOT_DIR/.build/apple/Products/Release"
if [[ ! -f "$BIN_DIR/CMDE" ]]; then
    echo "Error: Universal binary not found at $BIN_DIR/CMDE" >&2
    exit 1
fi

echo "==> Assembling ${BUNDLE_DIR}..."
rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Resources"

cp "$BIN_DIR/CMDE" "$BUNDLE_DIR/Contents/MacOS/CMDE"
cp "$BIN_DIR/cmde-cli" "$BUNDLE_DIR/Contents/MacOS/cmde-cli"

echo "==> Generating AppIcon.icns..."
swift "$ROOT_DIR/scripts/generate-icon.swift" "$ROOT_DIR/Resources/AppIcon.png" "$BUNDLE_DIR/Contents/Resources/AppIcon.icns"

cat > "$BUNDLE_DIR/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Classic Mac Disc Extractor</string>
    <key>CFBundleExecutable</key>
    <string>CMDE</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.cmde.ClassicMacDiscExtractor</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>CMDE</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>12.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Classic Mac Disc Image</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>iso</string>
                <string>cdr</string>
                <string>toast</string>
                <string>dsk</string>
                <string>hfv</string>
                <string>hfs</string>
                <string>img</string>
                <string>bin</string>
                <string>dmg</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF

echo "==> Ad-hoc code signing ${BUNDLE_DIR}..."
codesign --force --deep --sign - "$BUNDLE_DIR"

echo "==> Verifying Universal 2 architectures and minimum macOS version..."
lipo -info "$BUNDLE_DIR/Contents/MacOS/CMDE"
lipo -info "$BUNDLE_DIR/Contents/MacOS/cmde-cli"
otool -l "$BUNDLE_DIR/Contents/MacOS/CMDE" | grep -E "architecture|minos" | head -n 6

echo "==> Done! App bundle ready at: $BUNDLE_DIR"
