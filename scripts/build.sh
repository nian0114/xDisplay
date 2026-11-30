#!/usr/bin/env bash
# xDisplay 统一编译 / 测试脚本。
#
#   scripts/build.sh [选项] <目标>...
#
# 目标：
#   core      Swift 核心库（协议 + 核心逻辑）单元测试
#   mac       构建 macOS 应用          → dist/macos/xDisplay.app
#   android   构建 Android 应用        → dist/android/xDisplay-<debug|release>.apk
#   test      运行全部测试（core、mac、android 的 JVM 测试）；不会影响正在运行的 xDisplay
#   all       构建 mac + android
#   clean     清理构建产物（build/、.build/、dist/、Gradle 缓存目录除外）
#
# 选项：
#   --release   构建发布版（默认调试版）。Android 发布版未签名，需自行签名后才能安装
#   -v          显示完整的构建输出（默认只写日志，失败时才打印末尾）
#   -h, --help  显示本帮助
#
# 日志位置：build/logs/<步骤>.log

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/src"
DIST="$ROOT/dist"
LOGS="$ROOT/build/logs"

CONFIG="Debug"
VARIANT="debug"
VERBOSE=0
TARGETS=()

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"; }

for arg in "$@"; do
  case "$arg" in
    --release) CONFIG="Release"; VARIANT="release" ;;
    -v) VERBOSE=1 ;;
    -h|--help) usage; exit 0 ;;
    core|mac|android|test|all|clean) TARGETS+=("$arg") ;;
    *) echo "未知参数：$arg" >&2; echo >&2; usage >&2; exit 2 ;;
  esac
done
[ ${#TARGETS[@]} -gt 0 ] || { usage >&2; exit 2; }

mkdir -p "$LOGS" "$DIST"

# ---------- 输出辅助 ----------
if [ -t 1 ]; then GREEN=$'\033[32m'; RED=$'\033[31m'; DIM=$'\033[2m'; OFF=$'\033[0m'; else GREEN=""; RED=""; DIM=""; OFF=""; fi
RESULTS=()

# 运行一个步骤：run <名称> <命令...>。输出写入日志，失败时打印末尾并退出。
run() {
  local name="$1"; shift
  local log="$LOGS/$name.log" start end
  start=$(date +%s)
  printf '%s▶ %s%s\n' "$DIM" "$name" "$OFF"
  # set -e 会在读取退出码之前终止脚本，所以这里临时关闭，自己判断结果
  local rc=0
  set +e
  if [ "$VERBOSE" = 1 ]; then
    "$@" 2>&1 | tee "$log"; rc=${PIPESTATUS[0]}
  else
    "$@" >"$log" 2>&1; rc=$?
  fi
  set -e
  end=$(date +%s)
  if [ "$rc" -ne 0 ]; then
    printf '%s✗ %s 失败（%ss）%s\n' "$RED" "$name" "$((end - start))" "$OFF"
    [ "$VERBOSE" = 1 ] || { echo "---- ${log}（末尾 40 行）----"; tail -n 40 "$log"; }
    exit "$rc"
  fi
  printf '%s✓ %s%s（%ss）\n' "$GREEN" "$name" "$OFF" "$((end - start))"
  RESULTS+=("$name")
}

need() { command -v "$1" >/dev/null 2>&1 || { echo "缺少依赖：$1。$2" >&2; exit 3; }; }

# ---------- 环境 ----------
android_sdk() {
  local c
  for c in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "$HOME/Library/Android/sdk"; do
    # 环境变量有时指向 SDK 的上一级目录，所以必须校验 platform-tools 是否存在
    if [ -n "$c" ] && [ -d "$c/platform-tools" ]; then echo "$c"; return 0; fi
  done
  return 1
}

prepare_android() {
  local sdk
  sdk="$(android_sdk)" || { echo "找不到 Android SDK。请安装 Android Studio，或设置 ANDROID_HOME 指向包含 platform-tools 的目录。" >&2; exit 3; }
  export ANDROID_HOME="$sdk"
  # local.properties 含本机路径，已被 .gitignore 忽略；缺失时自动生成
  [ -f "$SRC/android/local.properties" ] || echo "sdk.dir=$sdk" > "$SRC/android/local.properties"
  need java "请安装 JDK 17 或更高版本（Android 构建需要）。"
}

prepare_mac() {
  need xcodebuild "请安装 Xcode。"
  need xcodegen "请执行 brew install xcodegen。"
}

# ---------- 步骤 ----------
do_core() {
  need swift "请安装 Xcode 命令行工具。"
  run core-test bash -c "cd '$SRC/XDisplayCore' && swift test"
}

mac_generate() { run mac-generate bash -c "cd '$SRC' && xcodegen generate"; }

do_mac() {
  prepare_mac
  mac_generate
  run "mac-build-$CONFIG" bash -c "cd '$SRC' && xcodebuild -project XDisplay.xcodeproj -scheme XDisplayMac -configuration $CONFIG -derivedDataPath build build"
  rm -rf "$DIST/macos"; mkdir -p "$DIST/macos"
  cp -R "$SRC/build/Build/Products/$CONFIG/xDisplay.app" "$DIST/macos/"
  echo "   产物：$DIST/macos/xDisplay.app"
}

do_mac_test() {
  prepare_mac
  mac_generate
  # 测试宿主使用独立状态目录（见 project.yml），不会碰正在运行的实例及其数据，也不需要结束它
  rm -rf /tmp/xdisplay-test-state
  run mac-test bash -c "cd '$SRC' && xcodebuild -project XDisplay.xcodeproj -scheme XDisplayMac -configuration Debug -derivedDataPath build test"
}

do_android() {
  prepare_android
  local task="assembleDebug" apk="app-debug.apk"
  if [ "$VARIANT" = release ]; then task="assembleRelease"; fi
  run "android-$VARIANT" bash -c "cd '$SRC/android' && ./gradlew :app:$task"
  if [ "$VARIANT" = release ]; then
    if [ -f "$SRC/android/app/build/outputs/apk/release/app-release.apk" ]; then
      apk="app-release.apk"
    else
      apk="app-release-unsigned.apk"
    fi
  fi
  rm -rf "$DIST/android"; mkdir -p "$DIST/android"
  cp "$SRC/android/app/build/outputs/apk/$VARIANT/$apk" "$DIST/android/xDisplay-$VARIANT.apk"
  echo "   产物：$DIST/android/xDisplay-$VARIANT.apk"
  if [ "$VARIANT" = release ] && [ "$apk" = "app-release-unsigned.apk" ]; then
    echo "   提示：发布版未签名，安装前请用 apksigner 签名（或配置 ANDROID_KEYSTORE_* 环境变量自动签名）。"
  fi
}

do_android_test() {
  prepare_android
  # cleanTest + --no-build-cache：否则 Gradle 会复用上次（或缓存里）的测试结果，等于没跑
  run android-test bash -c "cd '$SRC/android' && ./gradlew --no-build-cache :protocol:cleanTest :client:cleanTest :protocol:test :client:test"
}

do_clean() {
  rm -rf "$SRC/build" "$SRC/XDisplayCore/.build" "$SRC/Tools/XDisplayTestClient/.build" "$SRC/XDisplay.xcodeproj" "$DIST"
  for d in "$SRC/android/build" "$SRC/android/app/build" "$SRC/android/protocol/build" "$SRC/android/client/build"; do rm -rf "$d"; done
  echo "已清理构建产物。"
}

# ---------- 执行 ----------
for t in "${TARGETS[@]}"; do
  case "$t" in
    core) do_core ;;
    mac) do_mac ;;
    android) do_android ;;
    all) do_mac; do_android ;;
    test) do_core; do_mac_test; do_android_test ;;
    clean) do_clean ;;
  esac
done

if [ ${#RESULTS[@]} -gt 0 ]; then
  printf '\n%s全部完成%s：%s\n' "$GREEN" "$OFF" "${RESULTS[*]}"
fi
