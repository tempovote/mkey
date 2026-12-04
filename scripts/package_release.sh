#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

INFO_PLIST="$ROOT_DIR/Sources/Support/Info.plist"
VERSION="${1:-}"
if [ -z "$VERSION" ]; then
    VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
fi
VERSION="${VERSION#v}"
VERSION="${VERSION#V}"

echo "==> Packaging XKey ${VERSION}"

if [ ! -d "$ROOT_DIR/XKey.xcodeproj" ] || [ "$ROOT_DIR/project.yml" -nt "$ROOT_DIR/XKey.xcodeproj/project.pbxproj" ]; then
    if command -v xcodegen >/dev/null 2>&1; then
        echo "==> Generating XKey.xcodeproj via xcodegen"
        xcodegen generate
    elif [ ! -d "$ROOT_DIR/XKey.xcodeproj" ]; then
        echo "Error: XKey.xcodeproj not found and xcodegen is not installed." >&2
        exit 1
    fi
fi

echo "==> Building Release app"
xcodebuild \
    -project "$ROOT_DIR/XKey.xcodeproj" \
    -scheme XKey \
    -configuration Release \
    -derivedDataPath "$ROOT_DIR/build" \
    build

APP_PATH="$ROOT_DIR/build/Build/Products/Release/XKey.app"
if [ ! -d "$APP_PATH" ]; then
    echo "Error: built app not found at $APP_PATH" >&2
    exit 1
fi

DIST_DIR="$ROOT_DIR/dist"
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"

ZIP_NAME="XKey-${VERSION}.zip"
DMG_NAME="XKey-${VERSION}.dmg"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"

echo "==> Creating $ZIP_NAME"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Creating $DMG_NAME"
DMG_STAGE="$(mktemp -d)"
trap 'rm -rf "$DMG_STAGE"' EXIT
/usr/bin/ditto "$APP_PATH" "$DMG_STAGE/XKey.app"
ln -s /Applications "$DMG_STAGE/Applications"
/usr/bin/hdiutil create \
    -volname "XKey ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

echo "==> Generating checksums.txt"
(
    cd "$DIST_DIR"
    /usr/bin/shasum -a 256 "$ZIP_NAME" "$DMG_NAME" > checksums.txt
)

echo "==> Done! Release artifacts in $DIST_DIR:"
ls -lh "$DIST_DIR"
cat "$DIST_DIR/checksums.txt"
