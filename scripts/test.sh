#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CLT_FRAMEWORKS="/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

if [[ -d "$CLT_FRAMEWORKS/Testing.framework" ]]; then
  swift test \
    --package-path "$ROOT_DIR" \
    --disable-xctest \
    --enable-swift-testing \
    -Xswiftc -Xfrontend -Xswiftc -disable-cross-import-overlays \
    -Xswiftc -F -Xswiftc "$CLT_FRAMEWORKS" \
    -Xlinker -F -Xlinker "$CLT_FRAMEWORKS" \
    -Xlinker -rpath -Xlinker "$CLT_FRAMEWORKS"
else
  swift test --package-path "$ROOT_DIR"
fi
