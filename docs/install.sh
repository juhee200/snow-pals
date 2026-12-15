#!/bin/sh
# SnowPals macOS one-line installer (no Xcode or Homebrew required)
# Usage: curl -fsSL https://juhee200.github.io/snow-pals/install.sh | sh
set -eu

REPO="juhee200/snow-pals"
LATEST_URL="https://github.com/${REPO}/releases/latest"
API_URL="https://api.github.com/repos/${REPO}/releases/latest"

echo "❄ SnowPals 설치를 시작합니다... (Installing SnowPals for macOS)"

# 1. Resolve latest tag via web redirect first (avoids unauthenticated GitHub API 403 rate limits)
TAG_NAME=""
DMG_URL=""
REDIRECT_URL="$(curl -fsSI -o /dev/null -w '%{redirect_url}' "$LATEST_URL" 2>/dev/null || true)"
TAG_NAME="$(printf '%s' "$REDIRECT_URL" | sed -n 's|.*/releases/tag/\([^/?#]*\).*|\1|p')"

if [ -n "$TAG_NAME" ]; then
    VERSION="${TAG_NAME#v}"
    VERSION="${VERSION#V}"
    DMG_URL="https://github.com/${REPO}/releases/download/${TAG_NAME}/SnowPals-${VERSION}.dmg"
else
    RELEASE_JSON="$(curl -fsSL -H "Accept: application/vnd.github+json" -H "User-Agent: SnowPals-Installer" "$API_URL")"
    TAG_NAME="$(printf '%s' "$RELEASE_JSON" | tr ',' '\n' | grep '"tag_name"' | head -n 1 | sed 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/')"
    DMG_URL="$(printf '%s' "$RELEASE_JSON" | tr ',' '\n' | grep '"browser_download_url"' | grep '\.dmg"' | head -n 1 | sed 's/.*"browser_download_url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/')"
fi

if [ -z "$DMG_URL" ]; then
    echo "오류: 최신 macOS DMG 다운로드 주소를 찾지 못했습니다." >&2
    exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/snowpals-install.XXXXXX")"
MOUNT_DIR="${TMP_DIR}/mnt"
DMG_FILE="${TMP_DIR}/SnowPals.dmg"

cleanup() {
    if [ -d "$MOUNT_DIR" ]; then
        hdiutil detach "$MOUNT_DIR" -quiet -force >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

# 2. Download DMG
echo "↓ 다운로드 중 (${TAG_NAME:-latest})..."
curl -fL --progress-bar "$DMG_URL" -o "$DMG_FILE"

# 3. Mount DMG and locate SnowPals.app
mkdir -p "$MOUNT_DIR"
hdiutil attach "$DMG_FILE" -nobrowse -readonly -mountpoint "$MOUNT_DIR" >/dev/null

SRC_APP="${MOUNT_DIR}/SnowPals.app"
if [ ! -d "$SRC_APP" ]; then
    echo "오류: DMG 안에서 SnowPals.app을 찾지 못했습니다." >&2
    exit 1
fi

# 4. Choose install directory (/Applications, fallback to ~/Applications if not writable)
if [ -w "/Applications" ]; then
    INSTALL_DIR="/Applications"
else
    INSTALL_DIR="${HOME}/Applications"
    mkdir -p "$INSTALL_DIR"
fi
TARGET_APP="${INSTALL_DIR}/SnowPals.app"
STAGING_APP="${INSTALL_DIR}/SnowPals.app.new"

# 5. Stop running instance if present
pkill -x SnowPals >/dev/null 2>&1 || true
i=0
while pgrep -x SnowPals >/dev/null 2>&1 && [ "$i" -lt 30 ]; do
    sleep 0.1
    i=$((i + 1))
done

# 6. Install app cleanly and clear quarantine flag
echo "→ ${TARGET_APP} 에 설치 중..."
rm -rf "$STAGING_APP"
cp -R "$SRC_APP" "$STAGING_APP"
rm -rf "$TARGET_APP"
mv "$STAGING_APP" "$TARGET_APP"
/usr/bin/xattr -dr com.apple.quarantine "$TARGET_APP" >/dev/null 2>&1 || true

# 7. Launch SnowPals
echo "✓ 설치 완료! SnowPals (${TAG_NAME:-latest})를 실행합니다."
open "$TARGET_APP"
