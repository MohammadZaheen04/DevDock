#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT_DIR/scripts/build.sh" "${1:-release}"

APP_BUNDLE="$ROOT_DIR/dist/DevDock.app"
echo "Opening $APP_BUNDLE..."
open "$APP_BUNDLE"
