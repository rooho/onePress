$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot 'onepress-otest.mjs'
& node $script @args
exit $LASTEXITCODE
