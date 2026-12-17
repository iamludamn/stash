#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Eaty"
BUILD_CONFIG="${1:-release}"
INSTALL_DIR="${2:-$HOME/Applications}"
APP_BUNDLE="$INSTALL_DIR/$APP_NAME.app"

cd "$ROOT_DIR"

echo "Building $APP_NAME ($BUILD_CONFIG)..."
swift build -c "$BUILD_CONFIG"

BIN_PATH="$ROOT_DIR/.build/$BUILD_CONFIG/$APP_NAME"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

# Keep the app bundle and README on the same vector artwork.
ICON_DIR="$(mktemp -d)"
trap 'rm -rf "$ICON_DIR"' EXIT
ICONSET="$ICON_DIR/$APP_NAME.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=""
    if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
    pixels=$((size * scale))
    sips -s format png -z "$pixels" "$pixels" assets/icon.svg \
      --out "$ICONSET/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$ICONSET" -o "$ICON_DIR/$APP_NAME.icns"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$ICON_DIR/$APP_NAME.icns" assets/EatyTemplate.svg "$APP_BUNDLE/Contents/Resources/"
cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Eaty</string>
    <key>CFBundleExecutable</key>
    <string>Eaty</string>
    <key>CFBundleIconFile</key>
    <string>Eaty.icns</string>
    <key>CFBundleIdentifier</key>
    <string>com.stash.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Eaty</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAccessibilityUsageDescription</key>
    <string>Eaty needs Accessibility access to capture selected text, save drafts, and paste back into your active input.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Eaty needs Screen Recording access to capture screenshots and record screen videos.</string>
</dict>
</plist>
EOF

# Prefer Apple Development / Developer ID identity so Screen Recording & Accessibility permissions persist across rebuilds
IDENT="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID/{print $2; exit}' || true)"
ACTUAL_SIGN=""
if [[ -n "$IDENT" ]]; then
  if codesign --force --deep --sign "$IDENT" "$APP_BUNDLE"; then
    ACTUAL_SIGN="$IDENT"
  else
    echo "Error: codesign failed for identity: $IDENT" >&2
    exit 1
  fi
else
  if codesign --force --deep --sign - "$APP_BUNDLE"; then
    ACTUAL_SIGN="ad-hoc"
  else
    echo "Error: ad-hoc codesign failed" >&2
    exit 1
  fi
fi

codesign --verify --deep --strict "$APP_BUNDLE"
VERIFIED_AUTHORITY="$(codesign -dvv "$APP_BUNDLE" 2>&1 | awk -F= '/^Authority=/{print $2; exit}' || true)"
echo "Built: $APP_BUNDLE (sign: ${VERIFIED_AUTHORITY:-$ACTUAL_SIGN})"
