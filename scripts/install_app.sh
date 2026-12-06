#!/usr/bin/env bash
set -euo pipefail

# HarnessNotes macOS 正式版一键编译与启动器安装脚本
# - 编译 Release 版 HarnessNotes.app（内含原生 AppIcon）
# - 同步编译 Release 版 harness-mcp 并内置到 App 包内
# - 安装到 /Applications/HarnessNotes.app 并刷新 LaunchServices 图标缓存

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-/tmp/HarnessNotesReleaseDerivedData}"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
DEST_APP="${INSTALL_DIR}/HarnessNotes.app"

echo "==> [1/4] 编译 Release 版 HarnessNotes.app ..."
xcodebuild \
  -project "${REPO_ROOT}/HarnessNotes.xcodeproj" \
  -scheme HarnessNotes \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "${DERIVED_DATA}" \
  build \
  -quiet

BUILT_APP="${DERIVED_DATA}/Build/Products/Release/HarnessNotes.app"
if [[ ! -d "${BUILT_APP}" ]]; then
  echo "错误：未找到构建产物 ${BUILT_APP}" >&2
  exit 1
fi

echo "==> [2/4] 编译 Release 版 harness-mcp 本地 MCP 服务 ..."
swift build \
  --package-path "${REPO_ROOT}/Packages/HarnessCore" \
  -c release \
  --product harness-mcp

MCP_BIN="${REPO_ROOT}/Packages/HarnessCore/.build/release/harness-mcp"
if [[ -f "${MCP_BIN}" ]]; then
  cp -f "${MCP_BIN}" "${BUILT_APP}/Contents/MacOS/harness-mcp"
  chmod +x "${BUILT_APP}/Contents/MacOS/harness-mcp"
fi

echo "==> [3/4] 安装到 ${DEST_APP} ..."
killall HarnessNotes 2>/dev/null || true
sleep 0.5
rm -rf "${DEST_APP}"
ditto "${BUILT_APP}" "${DEST_APP}"

# 优先使用环境变量或本机已安装的正式代码签名证书（避免重新打包后 Keychain/文件夹权限反复弹窗），无可用证书时回退 ad-hoc
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -q "OpenContexts Release Signing"; then
    SIGN_IDENTITY="OpenContexts Release Signing"
  elif security find-identity -v -p codesigning 2>/dev/null | grep -q "AI Desktop Assistant"; then
    SIGN_IDENTITY="AI Desktop Assistant"
  else
    SIGN_IDENTITY="-"
  fi
fi

echo "==> 使用签名证书：${SIGN_IDENTITY}"
codesign --force --deep --options runtime --entitlements "${REPO_ROOT}/HarnessNotesApp/HarnessNotes.entitlements" --sign "${SIGN_IDENTITY}" "${DEST_APP}" 2>/dev/null \
  || codesign --force --deep --entitlements "${REPO_ROOT}/HarnessNotesApp/HarnessNotes.entitlements" --sign "${SIGN_IDENTITY}" "${DEST_APP}" \
  || codesign --force --deep --sign - "${DEST_APP}"

# 刷新 LaunchServices 注册与系统图标缓存，确保 Spotlight / Launchpad / Dock 立即显示新图标
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -f "${DEST_APP}" || true
fi
touch "${DEST_APP}"

echo "==> [4/4] 启动正式版 HarnessNotes ..."
open "${DEST_APP}"
echo "✅ 安装完成：${DEST_APP}（现在可在 Spotlight / 启动台 / 应用程序 / 程序坞中直接启动）"
