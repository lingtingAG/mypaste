#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
case "$CONFIG" in
    debug|release) ;;
    *)
        echo "Usage: $0 [debug|release]" >&2
        exit 1
        ;;
esac
cd "$ROOT"

VERSION_FILE="$ROOT/Sources/MyPasteCore/AppVersion.swift"
if [ ! -f "$VERSION_FILE" ]; then
    echo "Missing AppVersion file: $VERSION_FILE" >&2
    exit 1
fi
MARKETING="$(sed -n 's/.*public static let marketing = "\(.*\)".*/\1/p' "$VERSION_FILE" | head -n 1)"
BUILD="$(sed -n 's/.*public static let build = "\(.*\)".*/\1/p' "$VERSION_FILE" | head -n 1)"
if [[ ! "$MARKETING" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
    echo "Invalid AppVersion.marketing: '${MARKETING:-}'" >&2
    exit 1
fi
if [[ ! "$BUILD" =~ ^[0-9]+$ ]]; then
    echo "Invalid AppVersion.build: '${BUILD:-}'" >&2
    exit 1
fi

swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/MyPaste.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/MyPaste" "$APP/Contents/MacOS/MyPaste"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$APP/Contents/Info.plist"
PLIST_MARKETING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
PLIST_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"
if [ "$PLIST_MARKETING" != "$MARKETING" ] || [ "$PLIST_BUILD" != "$BUILD" ]; then
    echo "Info.plist version $PLIST_MARKETING ($PLIST_BUILD) does not match AppVersion $MARKETING ($BUILD)" >&2
    exit 1
fi
echo "Version: $MARKETING ($BUILD)"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

xattr -cr "$APP" 2>/dev/null || true
# 单二进制无需 --deep（Apple 已不推荐），直接对 bundle 签名
codesign --force --sign - --identifier com.mypaste.app "$APP" >/dev/null
codesign --verify --strict "$APP"

echo "Built: $APP"
echo "Run:   open \"$APP\""
echo "Note:  Ad-hoc signed; every rebuild changes the signature, so Screen Recording"
echo "       permission may need to be granted again in System Settings."
