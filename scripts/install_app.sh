#!/usr/bin/env bash
set -euo pipefail

# HarnessNotes macOS 正式版一键编译与启动器安装脚本
# - 编译 Release 版 HarnessNotes.app（内含原生 AppIcon）
# - 同步编译 Release 版 harness-mcp 并内置到 App 包内
# - 安装到 /Applications/HarnessNotes.app 并刷新 LaunchServices 图标缓存
# - 默认先执行 scripts/verify.sh 回归门禁；传入 --skip-verify 可跳过（快速复装）
# - --package-only 在 DerivedData 中保留签名后的完整应用包，供交付验收

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DERIVED_DATA="${DERIVED_DATA:-/tmp/HarnessNotesReleaseDerivedData}"
INSTALL_DIR="${INSTALL_DIR:-/Applications}"
DEST_APP="${INSTALL_DIR}/HarnessNotes.app"

SKIP_VERIFY=0
PACKAGE_ONLY=0
for arg in "$@"; do
  case "${arg}" in
    --skip-verify) SKIP_VERIFY=1 ;;
    --package-only) PACKAGE_ONLY=1 ;;
    *)
      echo "错误：未知参数 ${arg}（支持 --skip-verify 和 --package-only）" >&2
      exit 2
      ;;
  esac
done

if [[ "${SKIP_VERIFY}" -eq 1 ]]; then
  echo "==> [0/4] 已跳过验证门禁（--skip-verify）"
else
  echo "==> [0/4] 运行验证门禁 scripts/verify.sh ..."
  "${REPO_ROOT}/scripts/verify.sh"
fi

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

MCP_BIN_DIR="$(swift build --package-path "${REPO_ROOT}/Packages/HarnessCore" -c release --show-bin-path)"
MCP_BIN="${MCP_BIN_DIR}/harness-mcp"
if [[ ! -f "${MCP_BIN}" || ! -x "${MCP_BIN}" ]]; then
  echo "错误：未找到可执行的 harness-mcp 构建产物 ${MCP_BIN}" >&2
  exit 1
fi
cp -f "${MCP_BIN}" "${BUILT_APP}/Contents/MacOS/harness-mcp"
chmod +x "${BUILT_APP}/Contents/MacOS/harness-mcp"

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
sign_bundle() {
  local identity="$1"
  shift
  codesign --force --sign "$identity" "$@" "${BUILT_APP}/Contents/MacOS/harness-mcp" \
    && codesign --force --sign "$identity" "$@" \
      --entitlements "${REPO_ROOT}/HarnessNotesApp/HarnessNotes.entitlements" "${BUILT_APP}"
}
sign_bundle "${SIGN_IDENTITY}" --options runtime 2>/dev/null \
  || sign_bundle "${SIGN_IDENTITY}" \
  || sign_bundle -
codesign --verify --deep --strict "${BUILT_APP}"

if [[ "${PACKAGE_ONLY}" -eq 1 ]]; then
  echo "已生成验收包：${BUILT_APP}"
  exit 0
fi

echo "==> [3/4] 安装到 ${DEST_APP} ..."
if pgrep -x HarnessNotes >/dev/null; then
  echo "HarnessNotes 正在运行。请正常退出后再次安装，应用包已准备好：${BUILT_APP}" >&2
  exit 1
fi
INSTALL_STAGE="$(mktemp -d "${INSTALL_DIR}/.HarnessNotes-install.XXXXXX")"
trap 'rm -rf "${INSTALL_STAGE}"' EXIT
ditto "${BUILT_APP}" "${INSTALL_STAGE}/HarnessNotes.app"
if [[ -e "${DEST_APP}" ]]; then
  mv "${DEST_APP}" "${INSTALL_STAGE}/previous.app"
fi
if ! mv "${INSTALL_STAGE}/HarnessNotes.app" "${DEST_APP}"; then
  if [[ -e "${INSTALL_STAGE}/previous.app" ]]; then
    if ! mv "${INSTALL_STAGE}/previous.app" "${DEST_APP}"; then
      trap - EXIT
      echo "请从 ${INSTALL_STAGE}/previous.app 恢复旧应用。" >&2
    fi
  fi
  exit 1
fi

# 刷新 LaunchServices 注册与系统图标缓存，确保 Spotlight / Launchpad / Dock 立即显示新图标
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -f "${DEST_APP}" || true
fi
touch "${DEST_APP}"

echo "==> [4/4] 启动正式版 HarnessNotes ..."
open "${DEST_APP}"
echo "✅ 安装完成：${DEST_APP}（现在可在 Spotlight / 启动台 / 应用程序 / 程序坞中直接启动）"
