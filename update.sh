#!/bin/bash
# 최신 소스/리소스로 빌드한 뒤 /Applications/SnowPals.app을 교체하고 재실행한다.
# --fast 또는 --app-only 옵션을 주면 DMG 생성을 생략해 더 빠르게 업데이트한다.
set -euo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" = "--fast" ] || [ "${1:-}" = "--app-only" ]; then
    ./build.sh --app-only
else
    ./build.sh
fi

TARGET="/Applications/SnowPals.app"
STAGING="/Applications/SnowPals.app.new"

pkill -x SnowPals 2>/dev/null || true
for _ in $(seq 1 30); do
    pgrep -x SnowPals >/dev/null 2>&1 || break
    sleep 0.1
done

rm -rf "$STAGING"
cp -R "build/SnowPals.app" "$STAGING"
rm -rf "$TARGET"
mv "$STAGING" "$TARGET"
open "$TARGET"
echo "업데이트 및 재실행 완료: $TARGET"
