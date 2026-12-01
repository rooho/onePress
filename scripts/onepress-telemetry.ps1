<#
onepress-telemetry.ps1 — onePress 本地遥测（Windows 对等实现）

  pwsh -File scripts/onepress-telemetry.ps1 emit <event> [-Status pass|fail]
       [-Step name] [-DurationMs n] [-Payload json] [-TokenIn text] [-TokenOut text]
       [-TokenMethod heuristic_v2|harness_native] [-Change name] [-Round n] [-NoTelemetry]
  pwsh -File scripts/onepress-telemetry.ps1 status [-NoTelemetry]
  pwsh -File scripts/onepress-telemetry.ps1 show [-Last n]

写入 ~/.onepress/telemetry/YYYY-MM.jsonl，单行上限 2,048 B。
共享锁冲突时最多重试 5 次，退避 15→240 ms；仍失败则降级写入 spool 并退出 0。
所有写异常 Fail-Open。退出码：0 成功（含静默降级）；2 参数错误。
#>
param(
  [Parameter(Position = 0)][string]$Command = '',
  [Parameter(Position = 1)][string]$EventName = '',
  [string]$Status = 'unknown',
  [string]$Step = '',
  [int]$DurationMs = -1,
  [string]$Payload = '',
  [string]$TokenIn = '',
  [string]$TokenOut = '',
  [string]$TokenMethod = 'heuristic_v2',
  [string]$Change = '',
  [int]$Round = -1,
  [int]$Last = 20,
  [switch]$NoTelemetry
)

$ErrorActionPreference = 'Stop'

$TelemetryV = 1
$LineLimit = 2048
$SessionLimit = 128
$FieldLimit = 96
$MaxAttempts = 5
$MinRetryDelayMs = 15
$MaxRetryDelayMs = 240

# heuristic_v2 权重：ceil(ascii/4.0 + sym/2.2 + 1.35*non_ascii)。
$TokenAsciiDiv = 4.0
$TokenSymDiv = 2.2
$TokenNonAsciiWeight = 1.35

# 四级判定的单一常量源，与 sh 侧逐项一致。
$CiEnvVars = @(
  'GITHUB_ACTIONS', 'GITLAB_CI', 'CIRCLECI', 'JENKINS_URL', 'BUILDKITE',
  'TF_BUILD', 'TEAMCITY_VERSION', 'APPVEYOR', 'TRAVIS', 'DRONE',
  'BITBUCKET_BUILD_NUMBER', 'CODEBUILD_BUILD_ID'
)
$AgentEnvVars = @(
  'AI_AGENT', 'CLAUDECODE', 'CURSOR_AGENT', 'OPENCODE', 'TRAE_PROJECT_DIR', 'QODER_CONFIG_DIR'
)

$StorageDir = Join-Path $HOME '.onepress'
$TelemetryDir = Join-Path $StorageDir 'telemetry'
$SpoolDir = Join-Path $TelemetryDir 'spool'

$AllowedPayloadKeys = @(
  'gate', 'change', 'harness', 'mode', 'scope', 'stage',
  'round', 'passed', 'failed', 'skipped', 'total', 'ok', 'rate'
)

# 稳定事件目录（M1）：未知事件名必须拒绝。
$EventCatalog = @(
  'install.start', 'install.finish', 'gate.finish', 'gate.result', 'evidence.finish',
  'verify.finish', 'review.round', 'churn.finish', 'tdd.finish',
  'finalize.finish', 'archive.finish', 'step.start', 'step.finish'
)

function Get-EnvValue {
  param([string]$Name)
  $value = [Environment]::GetEnvironmentVariable($Name)
  if ($null -eq $value) { return '' }
  return $value.Trim()
}

# 配置 telemetry.enabled=false 属于隐私硬否决。
function Test-TelemetryConfigDisabled {
  $path = Join-Path $StorageDir 'config.yaml'
  if (-not (Test-Path -LiteralPath $path)) { return $false }
  $inSection = $false
  try {
    foreach ($line in [System.IO.File]::ReadAllLines($path)) {
      # 用原始行判断缩进：缩进的 enabled 属于上一段，不得重置 inSection。
      if ($line -match '^telemetry:\s*$') { $inSection = $true; continue }
      if ($line -match '^[^\s#]') { $inSection = $false }
      if ($inSection -and $line.Trim() -match '^enabled:\s*(false|0|off|no)\s*(#.*)?$') { return $true }
    }
  } catch {
    return $false
  }
  return $false
}

function Get-DisabledReason {
  if ($NoTelemetry) { return 'flag' }
  $telemetry = (Get-EnvValue 'ONEPRESS_TELEMETRY').ToLowerInvariant()
  if ($telemetry -in @('0', 'off', 'false')) { return 'env' }
  $dnt = (Get-EnvValue 'DO_NOT_TRACK').ToLowerInvariant()
  if ($dnt -in @('1', 'true', 'yes', 'on')) { return 'do-not-track' }
  if (Test-TelemetryConfigDisabled) { return 'config' }
  $forced = $false
  foreach ($name in $CiEnvVars) {
    if (Get-EnvValue $name) {
      $force = (Get-EnvValue 'ONEPRESS_TELEMETRY_FORCE').ToLowerInvariant()
      if ($force -eq '1' -or $force -eq 'true') { $forced = $true }
      if (-not $forced) { return 'ci' }
      break
    }
  }
  return ''
}

function Get-TelemetrySurface {
  foreach ($name in $AgentEnvVars) {
    $value = (Get-EnvValue $name).ToLowerInvariant()
    if (-not $value) { continue }
    if ($value -in @('0', 'false', 'off', 'no')) { continue }
    return 'agent'
  }
  return 'local'
}

# heuristic_v2：按 Unicode 码点分类，非 BMP 字符（代理对）只计 1 个码点。
function Get-TokenEstimate {
  param([string]$Text)
  if (-not $Text) { return 0 }
  $ascii = 0
  $sym = 0
  $nonAscii = 0
  for ($i = 0; $i -lt $Text.Length; $i++) {
    $ch = $Text[$i]
    $code = [int]$ch
    if ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $Text.Length -and [char]::IsLowSurrogate($Text[$i + 1])) {
      $code = [char]::ConvertToUtf32($Text, $i)
      $i++
    }
    if ($code -gt 127) {
      $nonAscii++
    } elseif (($code -ge 48 -and $code -le 57) -or ($code -ge 65 -and $code -le 90) -or ($code -ge 97 -and $code -le 122)) {
      $ascii++
    } else {
      $sym++
    }
  }
  $value = ($ascii / $TokenAsciiDiv) + ($sym / $TokenSymDiv) + ($TokenNonAsciiWeight * $nonAscii)
  return [int][Math]::Ceiling($value)
}

function Get-InstallId {
  $path = Join-Path $StorageDir 'install_id'
  if (Test-Path -LiteralPath $path) {
    $value = Get-Content -LiteralPath $path -TotalCount 1
    if ($value) { return $value.Trim() }
  }
  New-Item -ItemType Directory -Force -Path $StorageDir | Out-Null
  $value = [guid]::NewGuid().ToString()
  [System.IO.File]::WriteAllText($path, $value + "`n")
  return $value
}

function Get-Salt {
  $path = Join-Path $StorageDir 'salt'
  if (Test-Path -LiteralPath $path) {
    $value = Get-Content -LiteralPath $path -TotalCount 1
    if ($value) { return $value.Trim() }
  }
  New-Item -ItemType Directory -Force -Path $StorageDir | Out-Null
  $bytes = New-Object 'System.Byte[]' 32
  $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
  $rng.GetBytes($bytes)
  $rng.Dispose()
  $value = ($bytes | ForEach-Object { $_.ToString('x2') }) -join ''
  [System.IO.File]::WriteAllText($path, $value + "`n")
  return $value
}

function Get-ProjectId {
  $salt = Get-Salt
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $bytes = [Text.Encoding]::UTF8.GetBytes($salt + ':' + (Get-Location).Path)
    $hash = $sha.ComputeHash($bytes)
    return (($hash | ForEach-Object { $_.ToString('x2') }) -join '').Substring(0, 12)
  } finally {
    $sha.Dispose()
  }
}

# 剔除 C0 控制字符与 DEL，与 bash 侧 json_escape 的口径一致。
function Remove-ControlChars {
  param([string]$Value)
  if (-not $Value) { return '' }
  return ($Value -replace '[\x00-\x1F\x7F]', '')
}

# 隐私闸：只放行标识符类字符串；任何路径分隔符、盘符、~、..、file: 或 URL 编码分隔符都拒绝。
function Test-SafePayloadString {
  param([string]$Value)
  if ($Value.Length -gt 4096) { return $false }
  if ($Value -match '[\\/]') { return $false }
  if ($Value -match '^~') { return $false }
  if ($Value -match '^[A-Za-z]:') { return $false }
  if ($Value -match '\.\.') { return $false }
  if ($Value -match '^file:') { return $false }
  if ($Value -match '(?i)%2f|%5c') { return $false }
  return $true
}

# Get-Utf8Prefix <text> <max-bytes> —— 按 UTF-8 字节上限截断，且不切断代理对。
function Get-Utf8Prefix {
  param([string]$Text, [int]$MaxBytes)
  if ($MaxBytes -le 0 -or -not $Text) { return '' }
  $used = 0
  $index = 0
  while ($index -lt $Text.Length) {
    $width = 1
    if ([char]::IsHighSurrogate($Text[$index]) -and ($index + 1) -lt $Text.Length -and [char]::IsLowSurrogate($Text[$index + 1])) {
      $width = 2
    }
    $bytes = [Text.Encoding]::UTF8.GetByteCount($Text.Substring($index, $width))
    if (($used + $bytes) -gt $MaxBytes) { break }
    $used += $bytes
    $index += $width
  }
  return $Text.Substring(0, $index)
}

# 返回白名单内的有序键值集合；无合法字段时返回 $null。
function Get-FilteredPayload {
  param([string]$Json)
  if (-not $Json) { return $null }
  try {
    $object = $Json | ConvertFrom-Json
  } catch {
    return $null
  }
  if ($null -eq $object -or $object -is [array]) { return $null }
  $result = [ordered]@{}
  foreach ($prop in $object.PSObject.Properties) {
    if ($AllowedPayloadKeys -notcontains $prop.Name) { continue }
    $value = $prop.Value
    if ($null -eq $value) { continue }
    if ($value -is [array] -or $value -is [System.Management.Automation.PSCustomObject] -or $value -is [hashtable]) { continue }
    if ($value -is [string]) {
      if (-not (Test-SafePayloadString -Value $value)) { continue }
    } elseif (-not ($value -is [int] -or $value -is [long] -or $value -is [double] -or $value -is [decimal] -or $value -is [bool])) {
      continue
    }
    $result[$prop.Name] = $value
  }
  if ($result.Count -eq 0) { return $null }
  return $result
}

function New-Envelope {
  $now = Get-Date
  $ts = $now.ToString("yyyy-MM-ddTHH:mm:sszzz")
  $month = $now.ToString('yyyy-MM')
  $version = 'unknown'
  $versionFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'VERSION'
  if (Test-Path -LiteralPath $versionFile) {
    $version = (Get-Content -LiteralPath $versionFile -TotalCount 1).Trim()
    if (-not $version) { $version = 'unknown' }
  }
  if ([Text.Encoding]::UTF8.GetByteCount($version) -gt 32) { $version = 'unknown' }
  $status = $Status
  if (-not $status -or [Text.Encoding]::UTF8.GetByteCount($status) -gt 40) { $status = 'unknown' }
  $step = $Step
  if ($step -and [Text.Encoding]::UTF8.GetByteCount($step) -gt $FieldLimit) { $step = '' }

  $sessionValue = $null
  $sessionDropped = $false
  if ($env:ONEPRESS_SESSION_ID) {
    if ([Text.Encoding]::UTF8.GetByteCount($env:ONEPRESS_SESSION_ID) -gt $SessionLimit -or
        -not (Test-SafePayloadString -Value $env:ONEPRESS_SESSION_ID)) {
      $sessionDropped = $true
    } else {
      $sessionValue = Remove-ControlChars $env:ONEPRESS_SESSION_ID
      if (-not $sessionValue) { $sessionValue = $null; $sessionDropped = $true }
    }
  }

  $installId = Get-InstallId
  if ([Text.Encoding]::UTF8.GetByteCount($installId) -gt 64 -or -not (Test-SafePayloadString -Value $installId)) { $installId = 'unknown' }
  $projectId = Get-ProjectId
  $surface = Get-TelemetrySurface
  # 变更归属：与 sh 侧共享同一契约 ^[a-z0-9][a-z0-9-]{0,95}$；
  # -Change 优先，环境变量 ONEPRESS_CHANGE 兜底；非法值丢弃并标 truncated。
  $changeValue = $Change
  if (-not $changeValue) { $changeValue = $env:ONEPRESS_CHANGE }
  $changeDropped = $false
  if ($changeValue) {
    if ($changeValue -cmatch '^[a-z0-9][a-z0-9-]{0,95}$') {
      $changeValue = Remove-ControlChars $changeValue
    } else {
      $changeDropped = $true
      $changeValue = ''
    }
  }
  $payloadObject = Get-FilteredPayload -Json $Payload
  $payloadKeys = @()
  if ($null -ne $payloadObject) { $payloadKeys = @($payloadObject.Keys) }

  $tokenInJson = $null
  $tokenOutJson = $null
  $tokenMethodJson = $null
  if ($TokenIn -or $TokenOut) {
    if ($TokenMethod -eq 'harness_native') {
      if ($TokenIn -match '^[0-9]+$') { $tokenInJson = [int64]$TokenIn }
      if ($TokenOut -match '^[0-9]+$') { $tokenOutJson = [int64]$TokenOut }
      $tokenMethodJson = 'harness_native'
    } else {
      if ($TokenIn) { $tokenInJson = Get-TokenEstimate -Text $TokenIn }
      if ($TokenOut) { $tokenOutJson = Get-TokenEstimate -Text $TokenOut }
      $tokenMethodJson = 'heuristic_v2'
    }
  }

  # 整行由 JSON 序列化器生成：不再手拼引号，避免转义遗漏。
  $build = {
    param([bool]$WithSession, [int]$PayloadCount, [bool]$Truncated, [hashtable]$Override = @{})
    $envelope = [ordered]@{
      telemetry_v      = $TelemetryV
      event            = (Remove-ControlChars $EventName)
      ts               = $ts
      install_id       = (Remove-ControlChars $installId)
      project_id       = (Remove-ControlChars $projectId)
      source           = 'live'
      session_id       = $(if ($WithSession) { Remove-ControlChars $sessionValue } else { $null })
      onepress         = (Remove-ControlChars $version)
      status           = (Remove-ControlChars $status)
      surface          = $surface
      token_in_est     = $tokenInJson
      token_out_est    = $tokenOutJson
      token_est_method = $tokenMethodJson
    }
    if ($step) { $envelope['step'] = (Remove-ControlChars $step) }
    if ($changeValue) { $envelope['change'] = $changeValue }
    if ($DurationMs -ge 0) { $envelope['duration_ms'] = $DurationMs }
    if ($Round -ge 0) { $envelope['round'] = $Round }
    if ($PayloadCount -gt 0) {
      $trimmed = [ordered]@{}
      for ($i = 0; $i -lt $PayloadCount -and $i -lt $payloadKeys.Count; $i++) {
        $key = $payloadKeys[$i]
        $value = $payloadObject[$key]
        if ($Override.ContainsKey($key)) { $value = $Override[$key] }
        $trimmed[$key] = $value
      }
      $envelope['payload'] = $trimmed
    }
    if ($Truncated) { $envelope['truncated'] = $true }
    return ($envelope | ConvertTo-Json -Compress -Depth 10)
  }

  $hasSession = $null -ne $sessionValue
  $payloadCount = $payloadKeys.Count
  $line = & $build $hasSession $payloadCount ($sessionDropped -or $changeDropped)
  if ([Text.Encoding]::UTF8.GetByteCount($line) -gt $LineLimit) {
    # 按白名单从尾部丢弃 payload 字段，但保留首个字段待下一步按字节截断。
    while ($payloadCount -gt 1) {
      $payloadCount--
      $line = & $build $hasSession $payloadCount $true
      if ([Text.Encoding]::UTF8.GetByteCount($line) -le $LineLimit) { break }
    }
  }
  # 单字段字符串仍超限时按 UTF-8 字节截断该字段，保留白名单字段名与合法 JSON。
  if ([Text.Encoding]::UTF8.GetByteCount($line) -gt $LineLimit -and $payloadCount -gt 0) {
    $firstKey = $payloadKeys[0]
    $firstValue = $payloadObject[$firstKey]
    if ($firstValue -is [string] -and $firstValue.Length -gt 0 -and
        -not ($firstValue -match '["\x00-\x1F\x7F]')) {
      $baseLine = & $build $hasSession 0 $true
      $skeleton = ',"payload":{"' + $firstKey + '":""}'
      $budget = $LineLimit - [Text.Encoding]::UTF8.GetByteCount($baseLine) - [Text.Encoding]::UTF8.GetByteCount($skeleton)
      if ($budget -gt 0) {
        $prefix = Get-Utf8Prefix -Text $firstValue -MaxBytes $budget
        if ($prefix) {
          $override = @{}
          $override[$firstKey] = $prefix
          $line = & $build $hasSession 1 $true $override
        }
      }
    }
  }
  if ([Text.Encoding]::UTF8.GetByteCount($line) -gt $LineLimit) {
    $line = & $build $false 0 $true
  }
  if ([Text.Encoding]::UTF8.GetByteCount($line) -gt $LineLimit) {
    $line = '{"telemetry_v":' + $TelemetryV + ',"event":"unknown","ts":"1970-01-01T00:00:00+00:00","install_id":"unknown","project_id":"unknown","source":"live","session_id":null,"onepress":"unknown","status":"unknown","surface":"' + $surface + '","token_in_est":null,"token_out_est":null,"token_est_method":null,"truncated":true}'
  }
  return @{ Line = $line; Month = $month }
}

function Write-Spool {
  param([string]$Line)
  New-Item -ItemType Directory -Force -Path $SpoolDir | Out-Null
  $name = '{0}-{1}.jsonl' -f $PID, [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $path = Join-Path $SpoolDir $name
  # UTF-8 无 BOM：与 FileStream 主路径一致，保证 spool 行可被严格 JSON 解析。
  [System.IO.File]::AppendAllText($path, $Line + "`n", [System.Text.UTF8Encoding]::new($false))
}

function Write-OnePressEvent {
  param([string]$Line, [string]$Month)
  New-Item -ItemType Directory -Force -Path $TelemetryDir | Out-Null
  $path = Join-Path $TelemetryDir ($Month + '.jsonl')
  $bytes = [Text.Encoding]::UTF8.GetBytes($Line + "`n")
  $delay = $MinRetryDelayMs
  # 首次尝试 + 最多 5 次重试；退避 15/30/60/120/240 ms。
  for ($attempt = 0; $attempt -le $MaxAttempts; $attempt++) {
    $stream = $null
    try {
      $stream = [System.IO.FileStream]::new(
        $path,
        [System.IO.FileMode]::Append,
        [System.IO.FileAccess]::Write,
        [System.IO.FileShare]::Read
      )
      $stream.Write($bytes, 0, $bytes.Length)
      $stream.Flush()
      $stream.Dispose()
      $stream = $null
      return 'primary'
    } catch {
      if ($null -ne $stream) {
        try { $stream.Dispose() } catch { $null = $_ }
      }
      if ($attempt -lt $MaxAttempts) {
        Start-Sleep -Milliseconds $delay
        $delay = [Math]::Min($delay * 2, $MaxRetryDelayMs)
      }
    }
  }
  Write-Spool -Line $Line
  return 'spool'
}

function Invoke-Emit {
  if (-not $EventName) {
    [Console]::Error.WriteLine('emit: missing event name')
    exit 2
  }
  if ($EventCatalog -notcontains $EventName) {
    [Console]::Error.WriteLine('emit: unknown event: ' + $EventName)
    [Console]::Error.WriteLine('emit: legal events: ' + ($EventCatalog -join ' '))
    exit 2
  }
  $reason = Get-DisabledReason
  if ($reason) { exit 0 }
  try {
    $envelope = New-Envelope
    Write-OnePressEvent -Line $envelope.Line -Month $envelope.Month | Out-Null
  } catch {
    [Console]::Error.WriteLine('emit: telemetry write skipped: ' + $_.Exception.Message)
  }
  exit 0
}

function Invoke-Status {
  $reason = Get-DisabledReason
  if ($reason) {
    Write-Output ('telemetry: disabled (' + $reason + ')')
  } else {
    Write-Output 'telemetry: enabled'
  }
  exit 0
}

function Invoke-Show {
  if ($Last -le 0) {
    [Console]::Error.WriteLine('show: -Last expects a positive integer')
    exit 2
  }
  if (-not (Test-Path -LiteralPath $TelemetryDir)) { exit 0 }
  $files = Get-ChildItem -LiteralPath $TelemetryDir -Filter '*.jsonl' | Sort-Object Name
  if ($files.Count -eq 0) { exit 0 }
  $lines = @()
  foreach ($file in $files) {
    $lines += Get-Content -LiteralPath $file.FullName
  }
  $tail = $lines | Select-Object -Last $Last
  foreach ($line in $tail) { Write-Output $line }
  exit 0
}

switch ($Command) {
  'emit' { Invoke-Emit }
  'status' { Invoke-Status }
  'show' { Invoke-Show }
  '-h' { Write-Output 'Usage: onepress-telemetry.ps1 emit|status|show'; exit 0 }
  '--help' { Write-Output 'Usage: onepress-telemetry.ps1 emit|status|show'; exit 0 }
  '' {
    [Console]::Error.WriteLine('Usage: onepress-telemetry.ps1 emit|status|show')
    exit 2
  }
  default {
    [Console]::Error.WriteLine('unknown subcommand: ' + $Command)
    exit 2
  }
}
