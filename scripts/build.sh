#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${1:-release}"
BUILD_DIR="$ROOT_DIR/.build/arm64-apple-macosx/$CONFIGURATION"
APP_BUNDLE="$ROOT_DIR/dist/DevDock.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RESOURCES_DIR="$CONTENTS/Resources"

echo "Building DevDock ($CONFIGURATION, arm64, macOS 14.0+)..."
swift build -c "$CONFIGURATION" --arch arm64 --package-path "$ROOT_DIR"

if [[ ! -x "$BUILD_DIR/DevDock" ]]; then
  # Fallback for older SwiftPM output layouts
  BUILD_DIR="$ROOT_DIR/.build/$CONFIGURATION"
fi

if [[ ! -x "$BUILD_DIR/DevDock" ]]; then
  echo "Error: Compiled DevDock binary not found." >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BUILD_DIR/DevDock" "$MACOS_DIR/DevDock"
chmod +x "$MACOS_DIR/DevDock"

sed \
  -e 's/$(DEVELOPMENT_LANGUAGE)/en/g' \
  -e 's/$(EXECUTABLE_NAME)/DevDock/g' \
  -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.devdock.app/g' \
  -e 's/$(PRODUCT_NAME)/DevDock/g' \
  -e 's/$(MACOSX_DEPLOYMENT_TARGET)/14.0/g' \
  "$ROOT_DIR/Resources/Info.plist" > "$CONTENTS/Info.plist"

printf 'APPL????' > "$CONTENTS/PkgInfo"

if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi

if [[ -d "$ROOT_DIR/Resources/Assets.xcassets" ]]; then
  cp -R "$ROOT_DIR/Resources/Assets.xcassets" "$RESOURCES_DIR/Assets.xcassets"
fi

echo "Applying ad-hoc code signature..."
codesign --force --deep --sign - --entitlements "$ROOT_DIR/Resources/DevDock.entitlements" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"

echo "Built and signed: $APP_BUNDLE"
