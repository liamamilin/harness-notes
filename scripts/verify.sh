#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/3] swift test (HarnessCore)"
swift test --package-path Packages/HarnessCore

echo "==> [2/3] swift build harness-mcp"
swift build --package-path Packages/HarnessCore --product harness-mcp

echo "==> [3/3] xcodebuild HarnessNotes (Debug)"
xcodebuild -project HarnessNotes.xcodeproj \
  -scheme HarnessNotes \
  -configuration Debug \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/HarnessNotesDerivedData \
  build

echo "==> verify.sh: ALL GREEN"
