#!/usr/bin/env bash
# One-command release to GitHub Releases: bump version -> build arm64 APK ->
# create Release + upload APK. Uses `gh` CLI (log in once with `gh auth login`).
#
# Usage:
#   bash release.sh
set -euo pipefail

cd "$(dirname "$0")"

OWNER="zyhlalala123"
REPO="simultaneous-interpretation"
GRADLE="/c/Users/Lenovo/.gradle/wrapper/dists/gradle-9.3.1-bin/9ot9r568e8zfvvd4mn8rbu1j0/gradle-9.3.1/bin/gradle"

echo "==> 0/5 检查 gh 登录"
if ! gh auth status >/dev/null 2>&1; then
  echo "需要先登录 GitHub，运行：gh auth login"
  echo "  - 选 GitHub.com -> HTTPS -> Login with web browser"
  echo "  - 若浏览器不便，选 'Paste an authentication token'，用私人令牌"
  exit 1
fi
GH_USER=$(gh api user --jq .login 2>/dev/null || echo "")
echo "    已登录: ${GH_USER:-未知}"

echo "==> 1/5 递增版本号"
VER=$(grep -m1 '^version:' pubspec.yaml | sed 's/^version:[[:space:]]*//' | tr -d '\r')
MAJOR=$(echo "$VER" | cut -d+ -f1 | cut -d. -f1)
MINOR=$(echo "$VER" | cut -d+ -f1 | cut -d. -f2)
PATCH=$(echo "$VER" | cut -d+ -f1 | cut -d. -f3)
BUILD=$(echo "$VER" | cut -d+ -f2)
NEWPATCH=$((PATCH + 1))
NEWBUILD=$((BUILD + 1))
NEWVER="${MAJOR}.${MINOR}.${NEWPATCH}+${NEWBUILD}"
TAG="v${MAJOR}.${MINOR}.${NEWPATCH}"
sed -i "s/^version:.*/version: $NEWVER/" pubspec.yaml
echo "    $VER -> $NEWVER  (tag $TAG)"

echo "==> 2/5 构建 arm64 APK（分包，加快下载）"
# gradle-wrapper.properties points to the local cached Gradle, so no download.
flutter build apk --debug --split-per-abi
APK=$(ls -t build/app/outputs/flutter-apk/app-arm64-v8a-debug.apk 2>/dev/null | head -1)
if [ -z "$APK" ] || [ ! -f "$APK" ]; then
  echo "分包构建失败，回退到通用包"
  APK="build/app/outputs/flutter-apk/app-debug.apk"
fi
if [ ! -f "$APK" ]; then
  echo "构建失败：找不到 APK"
  exit 1
fi
echo "    APK: $APK ($(du -h "$APK" | cut -f1))"

echo "==> 3/5 检查仓库存在且 gh 有权限"
if ! gh repo view "$OWNER/$REPO" >/dev/null 2>&1; then
  echo "仓库 $OWNER/$REPO 不可访问（不存在 / 私有 / 无权限）。"
  echo "  1) 确认已在 GitHub 创建该仓库并保持 Public"
  echo "  2) 确认当前 gh 账号对仓库有写权限"
  echo "  可用 'gh repo create $OWNER/$REPO --public' 创建"
  exit 1
fi

echo "==> 4/5 git 提交版本号并打 tag"
git add pubspec.yaml android/app/build.gradle.kts 2>/dev/null || true
git commit -m "release $TAG" --allow-empty || true
git remote get-url origin >/dev/null 2>&1 || \
  git remote add origin "https://github.com/$OWNER/$REPO.git"
git push origin HEAD:master 2>/dev/null || git push origin HEAD:main || true
git tag -f "$TAG" || true
git push -f origin "$TAG" 2>/dev/null || true

echo "==> 5/5 创建 GitHub Release 并上传 APK"
gh release create "$TAG" "$APK" \
  --repo "$OWNER/$REPO" \
  --title "$TAG" \
  --notes "自动构建发布 $TAG — $(date '+%Y-%m-%d %H:%M')" \
  --target master 2>/dev/null || \
gh release create "$TAG" "$APK" \
  --repo "$OWNER/$REPO" \
  --title "$TAG" \
  --notes "自动构建发布 $TAG — $(date '+%Y-%m-%d %H:%M')" \
  --target main

echo ""
echo "✅ 发布完成！应用「软件更新」卡片已预填 $OWNER/$REPO，直接点检查更新即可。"
echo "    Release 地址: https://github.com/$OWNER/$REPO/releases/tag/$TAG"
