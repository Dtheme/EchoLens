#!/usr/bin/env bash
# Build and launch EchoLens.app (kills a running instance first).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/Scripts/build_app.sh" "${1:-debug}"
pkill -x EchoLens 2>/dev/null || true
for _ in $(seq 1 80); do
  if ! pgrep -x EchoLens >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done
open "$ROOT/build/EchoLens.app"
