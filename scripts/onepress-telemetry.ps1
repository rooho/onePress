# onepress-telemetry.ps1 — 参数透传垫片，业务逻辑位于 onepress-telemetry.mjs。
# 信封契约：固定 "source":"live"；变更字段 envelope['change']；正则 ^[a-z0-9][a-z0-9-]{0,95}$。
& node (Join-Path $PSScriptRoot 'onepress-telemetry.mjs') @args
exit $LASTEXITCODE
