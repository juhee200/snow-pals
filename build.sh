#!/bin/bash
# SnowPals.app과 설치용 SnowPals.dmg를 build/ 아래에 만든다.
# --app-only 옵션을 주면 DMG 생성을 생략하고 SnowPals.app만 빠르게 만든다.
set -euo pipefail
cd "$(dirname "$0")"

APP_ONLY=0
if [ "${1:-}" = "--app-only" ]; then
    APP_ONLY=1
fi

PROJECT_DIR="$(pwd)"
BUILD_TIME="$(date '+%Y-%m-%d %H:%M')"
APP="build/SnowPals.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/art

# Apple Silicon과 Intel 맥에서 모두 실행되는 유니버설 바이너리
echo "[1/5] arm64 빌드 중..."
swiftc -O -target "arm64-apple-macos13.0" Sources/*.swift -o "build/SnowPals-arm64"
echo "[2/5] x86_64 빌드 중..."
swiftc -O -target "x86_64-apple-macos13.0" Sources/*.swift -o "build/SnowPals-x86_64"
lipo -create build/SnowPals-arm64 build/SnowPals-x86_64 -output "$APP/Contents/MacOS/SnowPals"
rm build/SnowPals-arm64 build/SnowPals-x86_64
cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :SnowPalsSourcePath string $PROJECT_DIR" "$APP/Contents/Info.plist" >/dev/null 2>&1 || \
    /usr/libexec/PlistBuddy -c "Set :SnowPalsSourcePath $PROJECT_DIR" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :SnowPalsBuildTime string $BUILD_TIME" "$APP/Contents/Info.plist" >/dev/null 2>&1 || \
    /usr/libexec/PlistBuddy -c "Set :SnowPalsBuildTime $BUILD_TIME" "$APP/Contents/Info.plist"
if [ -d Resources/Themes ]; then
    mkdir -p "$APP/Contents/Resources/Themes"
    cp -R Resources/Themes/* "$APP/Contents/Resources/Themes/"
fi
if [ -d Resources/Sweeper ]; then
    mkdir -p "$APP/Contents/Resources/Sweeper"
    cp Resources/Sweeper/*.png "$APP/Contents/Resources/Sweeper/"
fi

# 아이콘은 앱이 직접 그린 PNG에서 만든다.
echo "[3/5] 앱 아이콘 생성 중..."
"$APP/Contents/MacOS/SnowPals" --dump-art build/art
ICONSET="build/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" build/art/icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" build/art/icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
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
mkdir -p build/dmg
cp -R "$APP" build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname "SnowPals" -srcfolder build/dmg -ov -format UDZO build/SnowPals.dmg >/dev/null
rm -rf build/dmg
echo "완료: $APP, build/SnowPals.dmg"
