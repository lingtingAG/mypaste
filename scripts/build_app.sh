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

# 版本号单一来源：格式校验前置，构建之前就能失败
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

# Info.plist 必须带版本键，否则后面 PlistBuddy Set 会失败：
# 放在构建前校验，可以早失败且不动任何产物
for key in CFBundleShortVersionString CFBundleVersion; do
    if ! /usr/libexec/PlistBuddy -c "Print :$key" "$ROOT/Resources/Info.plist" >/dev/null 2>&1; then
        echo "Resources/Info.plist is missing $key" >&2
        exit 1
    fi
done

# 本机内层 sandbox-exec 被系统拒绝（不加会报 Invalid manifest），与 AGENTS.md 约定一致
swift build --disable-sandbox -c "$CONFIG"
BIN_DIR="$(swift build --disable-sandbox -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/MyPaste.app"
# 先在暂存目录里组装并校验，全部通过才替换旧产物：
# 版本回读或签名校验失败时，旧的 .app 仍然完好，不会被半成品顶掉
STAGE="$ROOT/build/.MyPaste.app.staging"
rm -rf "$STAGE"
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

cp "$BIN_DIR/MyPaste" "$STAGE/Contents/MacOS/MyPaste"
cp "$ROOT/Resources/Info.plist" "$STAGE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MARKETING" "$STAGE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$STAGE/Contents/Info.plist"
PLIST_MARKETING="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGE/Contents/Info.plist")"
PLIST_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$STAGE/Contents/Info.plist")"
if [ "$PLIST_MARKETING" != "$MARKETING" ] || [ "$PLIST_BUILD" != "$BUILD" ]; then
    echo "Info.plist version $PLIST_MARKETING ($PLIST_BUILD) does not match AppVersion $MARKETING ($BUILD)" >&2
    exit 1
fi
echo "Version: $MARKETING ($BUILD)"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$STAGE/Contents/Resources/AppIcon.icns"
fi

xattr -cr "$STAGE" 2>/dev/null || true
# 单二进制无需 --deep（Apple 已不推荐），直接对 bundle 签名
codesign --force --sign - --identifier com.mypaste.app "$STAGE" >/dev/null
codesign --verify --strict "$STAGE"

# 全部校验通过后才替换旧产物：先挪走旧包，再换上新包；
# 任一步失败都恢复旧包，避免新旧同时消失
BACKUP="$ROOT/build/.MyPaste.app.backup"
rm -rf "$BACKUP"
if [ -d "$APP" ]; then
    mv "$APP" "$BACKUP"
fi
if ! mv "$STAGE" "$APP"; then
    if [ -d "$BACKUP" ]; then
        mv "$BACKUP" "$APP" || true
    fi
    echo "Failed to replace $APP; previous build restored" >&2
    exit 1
fi
rm -rf "$BACKUP"
trap - EXIT

echo "Built: $APP"
echo "Run:   open \"$APP\""
echo "Note:  Ad-hoc signed; every rebuild changes the signature, so Screen Recording"
echo "       permission may need to be granted again in System Settings."
