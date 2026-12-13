#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

EXPECTED_MCP_TOOLS=(
  search_knowledge
  list_anchors
  read_anchor
  capture_raw_entry
  propose_anchor_edit
  list_recent_raw
)

echo "==> [1/5] EditorWeb tests and generated resources"
npm --prefix EditorWeb test
npm --prefix EditorWeb run build -- --check

echo "==> [2/5] swift test (HarnessCore)"
swift test --package-path Packages/HarnessCore

echo "==> [3/5] swift build harness-mcp"
swift build --package-path Packages/HarnessCore --product harness-mcp

echo "==> [4/5] harness-mcp stdio JSON-RPC smoke test"
# .build/debug may hold a stale binary from an older build system; ask SwiftPM for the live path.
MCP_BIN="$(swift build --package-path Packages/HarnessCore --show-bin-path)/harness-mcp"
[[ -x "$MCP_BIN" ]] || { echo "harness-mcp binary not found: $MCP_BIN" >&2; exit 1; }

MCP_TMP_VAULT="$(mktemp -d -t harness-mcp-smoke)"
trap 'rm -rf "$MCP_TMP_VAULT"' EXIT

MCP_OUTPUT="$(printf '%s\n%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"verify.sh","version":"1.0"}}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  | "$MCP_BIN" --vault "$MCP_TMP_VAULT")"

echo "$MCP_OUTPUT" | jq -e . > /dev/null \
  || { echo "harness-mcp stdout is not valid JSON:" >&2; echo "$MCP_OUTPUT" >&2; exit 1; }

echo "$MCP_OUTPUT" | jq -se 'map(select(.id == 1)) | .[0].result.protocolVersion | type == "string"' > /dev/null \
  || { echo "initialize response missing result.protocolVersion" >&2; echo "$MCP_OUTPUT" >&2; exit 1; }

MCP_TOOL_NAMES="$(echo "$MCP_OUTPUT" | jq -sr 'map(select(.id == 2)) | .[0].result.tools[].name')"
for tool in "${EXPECTED_MCP_TOOLS[@]}"; do
  grep -qx "$tool" <<< "$MCP_TOOL_NAMES" \
    || { echo "tools/list missing tool: $tool" >&2; echo "$MCP_TOOL_NAMES" >&2; exit 1; }
done
echo "harness-mcp smoke OK: $(echo "$MCP_OUTPUT" | jq -sr 'map(select(.id == 1)) | .[0].result.serverInfo | "\(.name) \(.version)"'), tools: $(echo "$MCP_TOOL_NAMES" | paste -sd ',' -)"

echo "==> [5/5] xcodebuild HarnessNotes (Debug)"
xcodebuild -project HarnessNotes.xcodeproj \
  -scheme HarnessNotes \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/HarnessNotesDerivedData \
  build

echo "==> verify.sh: ALL GREEN"
