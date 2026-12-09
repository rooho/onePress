#!/bin/sh
# onepress-telemetry.sh — 参数透传垫片；业务逻辑位于 onepress-telemetry.mjs。
SELF_DIR=$(cd "$(dirname "$0")" && pwd)
exec node "$SELF_DIR/onepress-telemetry.mjs" "$@"
