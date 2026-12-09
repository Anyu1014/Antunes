#!/bin/bash
# 发行产物：build/latest/Antunes-<version>.apk / .ipa
# 用法：Scripts/package.sh [android|ios|all|clean]（默认 all）；iOS 需 KUMONE_TEAM_ID
# 旧产物按 build/history/ 归档，文件名不再带 -android / -ios-unsigned 后缀。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$ROOT/src"
LATEST="$ROOT/build/latest"
HISTORY="$ROOT/build/history"
[ -f /Users/y/toolchains/env.sh ] && . /Users/y/toolchains/env.sh

if [ "${1:-all}" = clean ]; then
  mkdir -p "$ROOT/.cache"
  # 保留 README.md：它是「这里放什么、可以整目录删」的说明，本身也是零成本文件。
  find "$ROOT/.cache" -mindepth 1 -maxdepth 1 ! -name README.md -exec rm -rf {} +
  exit 0
fi

VERSION="$(grep -o "versionName '[^']*'" "$SRC/android/app/build.gradle" | head -1 | sed "s/.*'\(.*\)'/\1/")"
[ -n "$VERSION" ] || { echo "读不到 versionName" >&2; exit 1; }

mkdir -p "$LATEST" "$HISTORY"
archive_old() { # 只归档本次平台，历史同名包永不覆盖。
  local extension="$1" archive="" f
  for f in "$LATEST"/Antunes-*."$extension"; do
    [ -f "$f" ] || continue
    if [ -z "$archive" ]; then
      archive="$(mktemp -d "$HISTORY/$(date +%Y%m%d-%H%M%S)-XXXXXX")"
    fi
    mv "$f" "$archive/"
  done
}

build_android() {
  ( cd "$SRC/android" && /Users/y/toolchains/bin/gradle assembleRelease -q )
  local apk="$SRC/android/app/build/outputs/apk/release/app-release.apk"
  [ -f "$apk" ] || { echo "release apk 不存在" >&2; exit 1; }
  archive_old apk
  cp "$apk" "$LATEST/Antunes-$VERSION.apk"
  echo "APK: $LATEST/Antunes-$VERSION.apk"
}

ios_version() {
  sed -n 's/^MARKETING_VERSION = //p' "$SRC/ios/Config/Shared.xcconfig" | tr -d '[:space:]'
}

# 构建号按版本锁定：同一个版本号第一次打包时定下 build number，
# 之后不管 Shared.xcconfig 里写的是多少，重打包都沿用这个数（避免同版本多个包号）。
ios_build_number() {
  local version="$1" lock="$SRC/ios/Config/BuildNumber-$1"
  if [ -f "$lock" ]; then
    tr -d '[:space:]' < "$lock"
  else
    local n
    n="$(sed -n 's/^CURRENT_PROJECT_VERSION = //p' "$SRC/ios/Config/Shared.xcconfig" | tr -d '[:space:]')"
    [ -n "$n" ] || { echo "读不到 iOS CURRENT_PROJECT_VERSION" >&2; exit 1; }
    printf '%s\n' "$n" > "$lock"
    printf '%s' "$n"
  fi
}

build_ios() {
  : "${KUMONE_TEAM_ID:?请设置 KUMONE_TEAM_ID，以本机开发签名生成可装机 IPA}"
  local version; version="$(ios_version)"
  [ -n "$version" ] || { echo "读不到 iOS MARKETING_VERSION" >&2; exit 1; }
  local build; build="$(ios_build_number "$version")"
  # 同一版本只认锁文件里的号；Shared.xcconfig 只在新版本第一次打包时当种子，见 AGENTS.md。
  local seed; seed="$(sed -n 's/^CURRENT_PROJECT_VERSION = //p' ios/Config/Shared.xcconfig | tr -d '[:space:]')"
  [ -n "$seed" ] && [ "$seed" != "$build" ] && echo "提示：Shared.xcconfig 的构建号是 $seed，本版沿用锁文件 $build"
  echo "iOS $version (build $build)"
  local dd="$SRC/ios/DerivedData"
  ( cd "$SRC" && /Users/y/toolchains/bin/xcodebuild -project ios/Antunes.xcodeproj -scheme Antunes -configuration Release \
      -sdk iphoneos -destination 'generic/platform=iOS' \
      CURRENT_PROJECT_VERSION="$build" \
      DEVELOPMENT_TEAM="$KUMONE_TEAM_ID" CODE_SIGN_STYLE=Automatic -allowProvisioningUpdates \
      -derivedDataPath "$dd" -quiet build )
  local app="$dd/Build/Products/Release-iphoneos/Antunes.app"
  [ -d "$app" ] || { echo "iOS .app 不存在" >&2; exit 1; }
  mkdir -p "$ROOT/.cache"
  local stage; stage="$(mktemp -d "$ROOT/.cache/package-ios-XXXXXX")"
  mkdir -p "$stage/Payload"
  cp -R "$app" "$stage/Payload/"
  local ipa="$stage/Antunes-$version.ipa"
  ( cd "$stage" && zip -qry "$ipa" Payload )
  archive_old ipa
  mv "$ipa" "$LATEST/Antunes-$version.ipa"
  rm -rf "$stage"
  echo "IPA: $LATEST/Antunes-$version.ipa"
}

# 发布快照：把本版安装包同步进 git 仓库的 dist/（分支里带上安装包，见 ~/.dsh/AGENTS.md）
sync_dist() {
  local version; version="$(ios_version)"
  mkdir -p "$SRC/dist"
  local f
  for f in "$LATEST"/Antunes-"$version".apk "$LATEST"/Antunes-"$version".ipa; do
    [ -f "$f" ] && cp -f "$f" "$SRC/dist/" && echo "DIST: $SRC/dist/$(basename "$f")"
  done
  [ -d "$SRC/dist" ] && echo "提示：dist/ 里的安装包需要随源码一起提交到同版本名分支（脚本不自动提交）。"
}

case "${1:-all}" in
  android) build_android; sync_dist ;;
  ios) build_ios; sync_dist ;;
  all) build_android; build_ios; sync_dist ;;
  *) echo "用法：$0 [android|ios|all]" >&2; exit 1 ;;
esac
