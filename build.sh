#!/bin/bash
# SnowPals.app과 설치용 SnowPals.dmg를 build/ 아래에 만든다.
# --app-only 옵션을 주면 DMG 생성을 생략하고 SnowPals.app만 빠르게 만든다.
# --release 옵션을 주면 비공개 Resources/와 로컬 경로를 제외하고 build/release/SnowPals-<버전>.dmg를 만든다.
set -euo pipefail
cd "$(dirname "$0")"

APP_ONLY=0
RELEASE=0
for arg in "$@"; do
    case "$arg" in
        --app-only) APP_ONLY=1 ;;
        --release)  RELEASE=1 ;;
        *)
            echo "알 수 없는 옵션: $arg" >&2
            exit 1
            ;;
    esac
done

PROJECT_DIR="$(pwd)"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M')"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)"
if [ "$RELEASE" -eq 1 ]; then
    OUT_DIR="build/release"
    DMG_PATH="$OUT_DIR/SnowPals-${VERSION}.dmg"
else
    OUT_DIR="build"
    DMG_PATH="$OUT_DIR/SnowPals.dmg"
fi
APP="$OUT_DIR/SnowPals.app"
rm -rf "$OUT_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT_DIR/art"

# Apple Silicon과 Intel 맥에서 모두 실행되는 유니버설 바이너리
echo "[1/5] arm64 빌드 중..."
swiftc -O -target "arm64-apple-macos13.0" Sources/*.swift -o "$OUT_DIR/SnowPals-arm64"
echo "[2/5] x86_64 빌드 중..."
swiftc -O -target "x86_64-apple-macos13.0" Sources/*.swift -o "$OUT_DIR/SnowPals-x86_64"
lipo -create "$OUT_DIR/SnowPals-arm64" "$OUT_DIR/SnowPals-x86_64" -output "$APP/Contents/MacOS/SnowPals"
rm "$OUT_DIR/SnowPals-arm64" "$OUT_DIR/SnowPals-x86_64"
cp Info.plist "$APP/Contents/Info.plist"
if [ "$RELEASE" -eq 0 ]; then
    /usr/libexec/PlistBuddy -c "Add :SnowPalsSourcePath string $PROJECT_DIR" "$APP/Contents/Info.plist" >/dev/null 2>&1 || \
        /usr/libexec/PlistBuddy -c "Set :SnowPalsSourcePath $PROJECT_DIR" "$APP/Contents/Info.plist"
fi
/usr/libexec/PlistBuddy -c "Add :SnowPalsBuildTime string $BUILD_TIME" "$APP/Contents/Info.plist" >/dev/null 2>&1 || \
    /usr/libexec/PlistBuddy -c "Set :SnowPalsBuildTime $BUILD_TIME" "$APP/Contents/Info.plist"
if [ "$RELEASE" -eq 0 ]; then
    if [ -d Resources/Themes ]; then
        mkdir -p "$APP/Contents/Resources/Themes"
        cp -R Resources/Themes/* "$APP/Contents/Resources/Themes/"
    fi
    if [ -d Resources/Sweeper ]; then
        mkdir -p "$APP/Contents/Resources/Sweeper"
        cp Resources/Sweeper/*.png "$APP/Contents/Resources/Sweeper/"
    fi
fi

# 아이콘은 앱이 직접 그린 PNG에서 만든다.
echo "[3/5] 앱 아이콘 생성 중..."
"$APP/Contents/MacOS/SnowPals" --dump-art "$OUT_DIR/art"
ICONSET="$OUT_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$OUT_DIR/art/icon.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$OUT_DIR/art/icon.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

echo "[4/5] 앱 서명 중..."
codesign --force --sign - "$APP"

if [ "$APP_ONLY" -eq 1 ]; then
    echo "완료: $APP"
    exit 0
fi

echo "[5/5] DMG 생성 중..."
mkdir -p "$OUT_DIR/dmg"
cp -R "$APP" "$OUT_DIR/dmg/"
ln -s /Applications "$OUT_DIR/dmg/Applications"
hdiutil create -volname "SnowPals" -srcfolder "$OUT_DIR/dmg" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$OUT_DIR/dmg"
echo "완료: $APP, $DMG_PATH"
if [ "$RELEASE" -eq 1 ]; then
    shasum -a 256 "$DMG_PATH"
fi
