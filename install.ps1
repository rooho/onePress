#Requires -Version 5.1
<#
.SYNOPSIS
    onePress 安装器（Windows PowerShell 5.1+ / PowerShell 7+）。

.DESCRIPTION
    把 OpenSpec × Superpowers × Tailwind/shadcn 方案包装进目标仓库。
    脚本自带全部校验，无需人工核对；任一步失败即中止并给出原因。

    在目标仓库根目录执行：
        .\install.ps1                        # 源 = 本脚本所在目录（已克隆模板包）
        .\install.ps1 -Harness qoder         # 只装 Qoder（auto 为默认，按目录探测）
        .\install.ps1 -Harness trae,cursor   # 只装 Trae + Cursor
        .\install.ps1 -Target D:\repo        # 指定目标仓库（默认当前目录）
        .\install.ps1 -DryRun                # 只打印计划，不落盘
        .\install.ps1 -NoTelemetry           # 跳过安装器遥测（install.start/install.finish）
        .\install.ps1 -UiUxProMax install    # 可选 ui-ux-pro-max 增强层（默认 skip）

    源不是本地包时（例如只想下载脚本），脚本会自动浅克隆：
        .\install.ps1 -Source '' -Repo https://github.com/rooho/onePress.git -Ref main

.PARAMETER Harness
    auto（默认，按 .qoder/ .opencode/ .trae/ .cursor/ 探测）/ qoder / opencode / trae / cursor / both / all，或用逗号组合多个。

.PARAMETER Source
    模板包根目录。留空则先取本脚本所在目录，再回退到浅克隆。

.PARAMETER Target
    目标仓库根目录，默认当前工作目录。

.PARAMETER DryRun
    只输出将要执行的动作，不写任何文件。

.PARAMETER UiUxProMax
    install | skip（默认 skip）。skip 不发起任何网络请求；install 失败降级为 SKIP (<原因>)。

.PARAMETER Yes
    无人值守：harness 无法探测时直接失败而不是交互询问。

.PARAMETER NoTelemetry
    跳过安装器遥测：本次调用不产生任何遥测事件；同时导出 ONEPRESS_TELEMETRY=off 供子进程继承。
#>
[CmdletBinding()]
param(
    [string]$Harness = 'auto',

    [string]$Source = '',

    [string]$Target = '',

    [string]$Repo = 'https://github.com/rooho/onePress.git',

    [string]$Ref = 'main',

    [switch]$DryRun,

    [switch]$ReconcileLock,

    [ValidateSet('install', 'skip')]
    [string]$UiUxProMax = 'skip',

    [switch]$Yes,

    [switch]$NoInit,

    [switch]$NoTelemetry
)

$ErrorActionPreference = 'Stop'

if ($NoTelemetry) { $env:ONEPRESS_TELEMETRY = 'off' }

$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:Written = New-Object System.Collections.ArrayList
$script:LockFiles = New-Object System.Collections.ArrayList
$script:Skipped = New-Object System.Collections.ArrayList
$script:Failures = New-Object System.Collections.ArrayList
$script:Protected = @{}
$script:UserProtected = @{}
$script:MountSkipped = @{}
$script:TempRoot = $null

$script:SkillRefLine = '> onepress: 执行本技能时 MUST 先加载技能 `onepress-discipline`（Token 纯净度、四态状态机、无障碍基线、破坏性操作防呆铁律）。'

# OpenSpec 2.0 工作流技能（.agents/skills/openspec-<slug>/SKILL.md）
$script:SkillSlugs = @(
    'apply-change',
    'archive-change',
    'bulk-archive-change',
    'continue-change',
    'explore',
    'ff-change',
    'new-change',
    'onboard',
    'propose',
    'sync-specs',
    'update-change',
    'verify-change'
)

# TSV 结构校验：非注释行必须恰好三列 Tab 分隔且三列非空，坏行立即中止（零写入）。
function Test-PlanFile {
    param([string]$Path)

    $n = 0
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        $n++
        if ($line.StartsWith('#')) { continue }
        $cells = $line.Split("`t")
        if ($cells.Count -ne 3 -or [string]::IsNullOrEmpty($cells[0]) -or
            [string]::IsNullOrEmpty($cells[1]) -or [string]::IsNullOrEmpty($cells[2])) {
            Stop-Install "install-plan.tsv: invalid separator at line $n"
        }
    }
}

# 写入清单唯一来源：install-plan.tsv（由 manifest.json 派生）。
function Get-PlanRows {
    param([string]$PackRoot, [hashtable]$HarnessSet, [string]$Phase)

    $planPath = Join-Rel $PackRoot 'install-plan.tsv'
    if (-not (Test-Path -LiteralPath $planPath)) { return @() }

    $active = @('harness:all', 'tooling')
    foreach ($h in @('qoder', 'opencode', 'trae', 'cursor')) {
        if ($HarnessSet.$h) { $active += ('harness:' + $h) }
    }

    $plan = New-Object System.Collections.ArrayList
    foreach ($line in (Get-Content -LiteralPath $planPath -Encoding UTF8)) {
        if ($line.StartsWith('#')) { continue }
        $cells = $line.Split("`t")
        if ($cells.Count -ne 3) { continue }
        if ($active -notcontains $cells[0]) { continue }
        $isCommand = $cells[2] -match '(^|/)commands/'
        if ($Phase -eq 'pre' -and $isCommand) { continue }
        if ($Phase -eq 'commands' -and -not $isCommand) { continue }
        [void]$plan.Add([pscustomobject]@{
                Source = $cells[1]
                Target = $cells[2]
                Layer  = $cells[0]
            })
    }
    return $plan
}

$script:OpenSpecConfigTemplate = @'
schema: onepress-v26

context: |
  Tech stack: <以实际项目为准>
  Workflow Methodology: Strict TDD (RED → GREEN → REFACTOR) for all logic changes.
  Validation Principle: Evidence Before Claims — no completion claim without fresh terminal output.

rules:
  proposal:
    - 注明涉及的 harness 与资产归属层级（harness 级 / tooling 级 / project 级）
    - 注明受影响的安装场景（全新安装 / 升级 / 回滚）
  specs:
    - 每条需求 MUST 使用 RFC 2119 关键词（SHALL/MUST/SHOULD/MAY）
    - 每条需求 MUST 至少包含一个 GIVEN/WHEN/THEN 场景，且场景具体可测试
  design:
    - 必须包含至少一条 ADR（Context / Decision / Alternatives considered / Rationale / Consequences）
    - 必须列出 3–5 条 Non-Goals（YAGNI）
    - 必须列出 Risks / Trade-offs 与缓解措施
    - "UI 变更 MUST 在 proposal.md 首行给出 **UI Change**: yes|no；yes 时必须产出 ui-spec.md 与 sandbox-preview.html"
  tasks:
    - 每个任务 MUST 为 2–5 分钟认知粒度
    - 每个任务 MUST 用反引号标注精确文件路径与验证命令
    - 含逻辑修改的任务 MUST 内嵌 RED / GREEN / REFACTOR 勾选
    - "文档/配置任务 MUST 写 TDD: N/A (<reason>)"
  plan:
    - 每个 Task MUST 包含 Files / Interfaces / TDD 步骤 / Run 与 Expected
    - 写完后 MUST 运行 scripts/onepress-plan-lint.sh 并修复所有 FAIL
  apply:
    - TDD 铁律：没有先失败的测试，绝不编写生产代码
    - 根因调试铁律：连续两次修复无效必须停止补丁并按四阶段溯源
    - 每个任务完成后 MUST 在 apply.md 粘贴真实命令输出与退出码
  verify-report:
    - 必须在终端重新运行测试/构建/lint/UI 门禁，禁止复用历史结果
    - 必须执行一次冷上下文代码盲审，Critical 与 Important 必须为 0
    - 必须运行 scripts/onepress-evidence-lint.sh 并修复所有 FAIL
'@

$script:UiComponentsTemplate = @'
# UI 组件注册表

> 本文件由 onePress 首次安装初始化，之后由 `/openspec-archive-change` 增量维护：每次归档把本次新建或改造的组件追加到对应分区，**只追加行，不重排、不删历史**。

## 使用说明

1. `/openspec-new-change` 起草 `ui-spec.md` 前 MUST 先检索本表，可复用的组件写入第 1 节复用表，不得重复造轮子。
2. 新增组件必须补齐：组件名称、路径、适用骨架 (Archetype)、核心 Props 签名。
3. 组件分级：`base`（无业务语义，如 DataTable）、`domain`（含业务语义，如 RoleBadge）。
4. `适用骨架` 列取值：`Dashboard-Grid` / `Master-Detail` / `Standard-CRUD-Table` / `Step-Wizard` / `Settings-Split`；通用组件填 `通用`。
5. 不收录纯布局容器与一次性页面片段。

## 基础组件（base）

| 组件名称 | 路径 | 适用骨架 (Archetype) | 核心 Props 签名 |
|----------|------|----------------------|-----------------|

## 业务组件（domain）

| 组件名称 | 路径 | 适用骨架 (Archetype) | 核心 Props 签名 |
|----------|------|----------------------|-----------------|
'@

function Write-Step {
    param([string]$Message)
    Write-Host ''
    Write-Host "== $Message" -ForegroundColor Cyan
}

function Write-Info {
    param([string]$Message)
    Write-Host "   $Message"
}

function Write-Ok {
    param([string]$Message)
    Write-Host "   [OK]   $Message" -ForegroundColor Green
}

function Write-Skip {
    param([string]$Message)
    Write-Host "   [SKIP] $Message" -ForegroundColor Yellow
    [void]$script:Skipped.Add($Message)
}

function Write-Warn {
    param([string]$Message)
    Write-Host "   [WARN] $Message" -ForegroundColor Yellow
}

function Write-Fail {
    param([string]$Message)
    Write-Host "   [FAIL] $Message" -ForegroundColor Red
    [void]$script:Failures.Add($Message)
}

function Stop-Install {
    param([string]$Message)
    Write-Host ''
    Write-Host "安装中止：$Message" -ForegroundColor Red
    if ($script:TempRoot -and (Test-Path -LiteralPath $script:TempRoot)) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    exit 1
}

function Join-Rel {
    param([string]$Root, [string]$Rel)
    return (Join-Path $Root ($Rel -replace '/', [System.IO.Path]::DirectorySeparatorChar))
}

function Convert-ToRel {
    param([string]$Root, [string]$FullPath)
    $rootNorm = $Root.TrimEnd('\', '/')
    return ($FullPath.Substring($rootNorm.Length + 1) -replace '\\', '/')
}

function Test-PackRoot {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    foreach ($rel in @('VERSION', 'opencode/opencode.json', 'qoder/skills/onepress-discipline/SKILL.md', 'trae/skills/onepress-discipline/SKILL.md', 'cursor/skills/onepress-discipline/SKILL.md', 'openspec-schema/onepress-v26/schema.yaml')) {
        if (-not (Test-Path -LiteralPath (Join-Rel $Path $rel))) { return $false }
    }
    return $true
}

function Resolve-PackSource {
    param([string]$Path)

    if ($Path) {
        $expanded = [System.IO.Path]::GetFullPath($Path)
        if (Test-PackRoot $expanded) { return $expanded }
        Write-Warn "-Source 指向的目录不是合法模板包根：$Path"
    }

    if ($PSScriptRoot -and (Test-PackRoot $PSScriptRoot)) { return $PSScriptRoot }

    Write-Info "本地未找到模板包，开始浅克隆 $Repo ($Ref)"
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('onepress-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $script:TempRoot = $tmp
    & git clone --depth 1 --branch $Ref $Repo $tmp 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { Stop-Install "git clone 失败：$Repo ($Ref)" }

    if (Test-PackRoot $tmp) { return $tmp }
    $sub = Join-Path $tmp 'onePress'
    if (Test-PackRoot $sub) { return $sub }
    Stop-Install '克隆成功但未找到模板包根（VERSION / opencode/ / qoder/ / trae/ / cursor/ / openspec-schema/ 缺失），请核对仓库布局。'
}

function Resolve-Harness {
    param([string]$Choice, [string]$TargetRoot, [switch]$AssumeYes)

    $hasQoder = Test-Path -LiteralPath (Join-Path $TargetRoot '.qoder')
    $hasOpenCode = Test-Path -LiteralPath (Join-Path $TargetRoot '.opencode')
    $hasTrae = Test-Path -LiteralPath (Join-Path $TargetRoot '.trae')
    $hasCursor = Test-Path -LiteralPath (Join-Path $TargetRoot '.cursor')

    $set = @{ qoder = $false; opencode = $false; trae = $false; cursor = $false }

    switch ($Choice) {
        'qoder' { $set.qoder = $true }
        'opencode' { $set.opencode = $true }
        'trae' { $set.trae = $true }
        'cursor' { $set.cursor = $true }
        'both' { $set.qoder = $true; $set.opencode = $true }
        'all' { $set.qoder = $true; $set.opencode = $true; $set.trae = $true; $set.cursor = $true }
        'auto' {
            if ($hasQoder -or $hasOpenCode -or $hasTrae -or $hasCursor) {
                $set.qoder = $hasQoder
                $set.opencode = $hasOpenCode
                $set.trae = $hasTrae
                $set.cursor = $hasCursor
            } else {
                $set = $null
            }
        }
        default {
            $tokens = @($Choice -split '[,+]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            if ($tokens.Count -eq 0) {
                Stop-Install "无效 -Harness：$Choice（可选 auto|qoder|opencode|trae|cursor|both|all，或用逗号组合）"
            }
            $any = $false
            foreach ($token in $tokens) {
                switch ($token) {
                    'qoder' { $set.qoder = $true; $any = $true }
                    'opencode' { $set.opencode = $true; $any = $true }
                    'trae' { $set.trae = $true; $any = $true }
                    'cursor' { $set.cursor = $true; $any = $true }
                    default { Stop-Install "无效 -Harness：$Choice（可选 auto|qoder|opencode|trae|cursor|both|all，或用逗号组合）" }
                }
            }
            if (-not $any) {
                Stop-Install "无效 -Harness：$Choice（可选 auto|qoder|opencode|trae|cursor|both|all，或用逗号组合）"
            }
        }
    }

    if (-not $set) {
        if ($AssumeYes) {
            Stop-Install '目标仓库未检测到 .qoder/、.opencode/、.trae/ 或 .cursor/，无法自动判定安装范围；请显式指定 -Harness qoder|opencode|trae|cursor|both|all。'
        }
        Write-Host ''
        Write-Host '目标仓库未检测到受支持的 AI 编码环境，请选择要安装的环境：' -ForegroundColor Yellow
        Write-Host '  1) Qoder'
        Write-Host '  2) OpenCode'
        Write-Host '  3) Trae'
        Write-Host '  4) Cursor'
        Write-Host '  5) 全部'
        $answer = Read-Host '输入 1 / 2 / 3 / 4 / 5（可用逗号组合多个，如 3,4）'
        $set = @{ qoder = $false; opencode = $false; trae = $false; cursor = $false }
        $tokens = @($answer -split '[,+ ]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        foreach ($token in $tokens) {
            switch ($token) {
                '1' { $set.qoder = $true }
                '2' { $set.opencode = $true }
                '3' { $set.trae = $true }
                '4' { $set.cursor = $true }
                '5' { $set.qoder = $true; $set.opencode = $true; $set.trae = $true; $set.cursor = $true }
                default { Stop-Install "无效选择：$answer" }
            }
        }
        if (-not ($set.qoder -or $set.opencode -or $set.trae -or $set.cursor)) {
            Stop-Install "无效选择：$answer"
        }
    }

    return $set
}

function Check-OpenSpecVersion {
    $cmd = Get-Command openspec -CommandType Application -ErrorAction SilentlyContinue
    if (-not $cmd) {
        Stop-Install '未检测到 openspec CLI（要求 >= 2.0.0）。安装：npm install -g @fission-ai/openspec@latest；或改用 onePress v1.1.0。'
    }

    $out = ''
    try { $out = [string](& openspec --version 2>$null | Select-Object -First 1) } catch { $out = '' }
    $m = [regex]::Match($out, '[0-9]+\.[0-9]+\.[0-9]+')
    if (-not $m.Success -or [int]($m.Value.Split('.')[0]) -lt 2) {
        $shown = if ($out) { $out.Trim() } else { '未知' }
        Stop-Install "OpenSpec CLI 版本不满足：当前 '$shown'，要求 >= 2.0.0。升级：npm install -g @fission-ai/openspec@latest；或改用 onePress v1.1.0。"
    }
    Write-Info "OpenSpec CLI：$($out.Trim())（>= 2.0.0）"
}

function Get-GitStatusPaths {
    param([string]$TargetRoot)

    $result = @{ modified = @{}; untracked = @{} }
    if (-not (Test-Path -LiteralPath (Join-Path $TargetRoot '.git'))) { return $result }

    Push-Location -LiteralPath $TargetRoot
    try {
        $out = & git status --porcelain --untracked-files=all 2>$null
    } finally {
        Pop-Location
    }

    foreach ($line in @($out)) {
        $text = [string]$line
        if ($text.Length -le 3) { continue }
        $status = $text.Substring(0, 2)
        $path = $text.Substring(3).Trim()
        if ($path -match ' -> ') { $path = ($path -split ' -> ')[-1] }
        $path = ($path.Trim('"') -replace '\\', '/')

        if ($status -eq '??') { $result.untracked[$path] = $true }
        else { $result.modified[$path] = $true }
    }
    return $result
}


function Test-CursorSharedSkills {
    if ($env:ONEPRESS_CURSOR_SHARED_SKILLS) { return $env:ONEPRESS_CURSOR_SHARED_SKILLS -ne '0' }
    $cursor = Get-Command cursor -ErrorAction SilentlyContinue
    if ($null -ne $cursor) {
        $help = & cursor --help 2>&1 | Out-String
        if ($help -match '\.agents/skills') { return $true }
    }
    return $false
}

$script:CursorSharedSkills = Test-CursorSharedSkills

function Copy-PackFile {
    param(
        [string]$PackRoot,
        [string]$TargetRoot,
        [hashtable]$GitStatus,
        [hashtable]$ManagedFiles,
        [pscustomobject]$Item
    )

    $srcPath = Join-Rel $PackRoot $Item.Source
    $dstPath = Join-Rel $TargetRoot $Item.Target

    if (-not (Test-Path -LiteralPath $srcPath)) {
        Write-Fail "模板缺失：$($Item.Source)"
        return
    }

    if ($Item.Target -like '.cursor/skills/onepress-otest/*' -and
        (Test-Path -LiteralPath $dstPath) -and
        $GitStatus.untracked.ContainsKey($Item.Target) -and
        -not $ManagedFiles.ContainsKey($Item.Target)) {
        $script:UserProtected[$Item.Target] = $true
        $script:Protected[$Item.Target] = $true
        Write-Skip "$($Item.Target)（已存在且不受 onePress 管理，保持原样）"
        return
    }

    if ($Item.Target -like '.cursor/skills/onepress-otest/*' -and
        (Test-Path -LiteralPath (Join-Rel $TargetRoot '.agents/skills/onepress-otest/SKILL.md')) -and
        $script:CursorSharedSkills) {
        if (-not $ManagedFiles.ContainsKey($Item.Target)) { $script:UserProtected[$Item.Target] = $true }
        $script:Protected[$Item.Target] = $true
        [void]$script:LockFiles.Add($Item.Target)
        Write-Skip "$($Item.Target)（共享技能可发现，跳过 Cursor 回退投影）"
        return
    }

    if ($GitStatus.modified.ContainsKey($Item.Target)) {
        $script:Protected[$Item.Target] = $true
        Write-Skip "$($Item.Target)（已跟踪文件存在未提交修改，保持原样）"
        return
    }

    if ((Test-Path -LiteralPath $dstPath) -and
        $GitStatus.untracked.ContainsKey($Item.Target) -and
        -not $ManagedFiles.ContainsKey($Item.Target)) {
        $script:Protected[$Item.Target] = $true
        Write-Skip "$($Item.Target)（已存在且不受 onePress 管理，保持原样）"
        return
    }

    if ($DryRun) {
        Write-Info "would write $($Item.Target)"
        [void]$script:Written.Add($Item.Target)
        [void]$script:LockFiles.Add($Item.Target)
        return
    }

    $dstDir = Split-Path -Parent $dstPath
    if (-not (Test-Path -LiteralPath $dstDir)) {
        New-Item -ItemType Directory -Path $dstDir -Force | Out-Null
    }

    Copy-Item -LiteralPath $srcPath -Destination $dstPath -Force
    Write-Ok $Item.Target
    [void]$script:Written.Add($Item.Target)
    [void]$script:LockFiles.Add($Item.Target)
}

function Mount-SkillReference {
    param([string]$TargetRoot, [hashtable]$GitStatus)

    $skillsDir = Join-Path $TargetRoot '.agents/skills'
    if (-not (Test-Path -LiteralPath $skillsDir)) {
        Write-Skip '.agents/skills/ 不存在，跳过技能挂载（由 openspec init 创建）'
        return
    }

    $files = @(Get-ChildItem -LiteralPath $skillsDir -Recurse -File -Filter 'SKILL.md' |
        Where-Object { $_.FullName -match '[\\/]openspec-[^\\/]+[\\/]SKILL\.md$' })
    if ($files.Count -eq 0) {
        Write-Skip '.agents/skills/openspec-*/SKILL.md 不存在，跳过技能挂载'
        return
    }

    $mounted = 0
    $skipped = 0
    foreach ($file in $files) {
        $rel = Convert-ToRel -Root $TargetRoot -FullPath $file.FullName
        $text = [System.IO.File]::ReadAllText($file.FullName, $script:Utf8NoBom)
        $head = [System.IO.File]::ReadAllBytes($file.FullName)
        $hasBom = ($head.Length -ge 3 -and $head[0] -eq 0xEF -and $head[1] -eq 0xBB -and $head[2] -eq 0xBF)

        if ($text -match 'onepress-discipline') {
            $skipped++
            Write-Skip "$rel（已含技能引用）"
            continue
        }
        if ($GitStatus.modified.ContainsKey($rel)) {
            $skipped++
            Write-Skip "$rel（已跟踪文件存在未提交修改，保持原样）"
            continue
        }

        $match = [regex]::Match($text, '^(?<bom>\uFEFF)?---[ \t]*\r?\n[\s\S]*?\r?\n---[ \t]*(?<eol>\r?\n|$)')
        if (-not $match.Success) {
            Write-Warn "$rel 无 YAML frontmatter，跳过技能挂载"
            $script:MountSkipped[$rel] = $true
            $skipped++
            continue
        }

        $eol = $match.Groups['eol'].Value
        if (-not $eol) { $eol = "`n" }

        $insertAt = $match.Index + $match.Length
        $insert = $eol + $script:SkillRefLine + $eol

        if ($DryRun) {
            Write-Info "would mount $rel (+1 line)"
            [void]$script:Written.Add("$rel (+1 line)")
            $mounted++
            continue
        }

        $outEnc = if ($hasBom) { New-Object System.Text.UTF8Encoding($true) } else { $script:Utf8NoBom }
        [System.IO.File]::WriteAllText($file.FullName, $text.Insert($insertAt, $insert), $outEnc)
        Write-Ok "$rel（+1 行技能引用）"
        [void]$script:Written.Add("$rel (+1 line)")
        $mounted++
    }

    Write-Info "技能挂载：mounted $mounted / skipped $skipped（共 $($files.Count) 个技能）"
}

function Migrate-NestedRules {
    param([string]$ConfigPath)

    $text = [System.IO.File]::ReadAllText($ConfigPath, $script:Utf8NoBom)
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = $text -split "`r?`n"

    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s+rules:\s*$') { $start = $i; break }
    }
    if ($start -lt 0) { return $false }

    $ctxEnd = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\S') { $ctxEnd = $i; break }
    }

    $rulesEnd = $ctxEnd
    for ($i = $start + 1; $i -lt $ctxEnd; $i++) {
        if ($lines[$i] -notmatch '^\s*$' -and $lines[$i] -notmatch '^    ') { $rulesEnd = $i; break }
    }

    $out = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -lt $start; $i++) { $out.Add($lines[$i]) }
    # Keep context text that follows the nested rules inside the context block.
    for ($i = $rulesEnd; $i -lt $ctxEnd; $i++) { $out.Add($lines[$i]) }
    $out.Add('')
    $out.Add('rules:')
    for ($i = $start + 1; $i -lt $rulesEnd; $i++) {
        $line = $lines[$i]
        if ($line -match '^  ') { $line = $line.Substring(2) }
        $out.Add($line)
    }
    for ($i = $ctxEnd; $i -lt $lines.Count; $i++) { $out.Add($lines[$i]) }

    [System.IO.File]::WriteAllText($ConfigPath, ($out -join $nl), $script:Utf8NoBom)
    return $true
}

function Ensure-RuleKey {
    param([string]$ConfigPath, [string]$Key, [string]$Rule)

    $text = [System.IO.File]::ReadAllText($ConfigPath, $script:Utf8NoBom)
    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = $text -split "`r?`n"

    if ($lines -match "^  $([regex]::Escape($Key)):") { return $false }

    $rulesIndex = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^rules:[ \t]*$') { $rulesIndex = $i; break }
    }
    if ($rulesIndex -lt 0) { return $false }

    $out = New-Object System.Collections.Generic.List[string]
    for ($i = 0; $i -le $rulesIndex; $i++) { $out.Add($lines[$i]) }
    $out.Add("  ${Key}:")
    $out.Add("    - $Rule")
    for ($i = $rulesIndex + 1; $i -lt $lines.Count; $i++) { $out.Add($lines[$i]) }

    [System.IO.File]::WriteAllText($ConfigPath, ($out -join $nl), $script:Utf8NoBom)
    return $true
}

function Ensure-RuleKeys {
    param([string]$ConfigPath)

    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'proposal' -Rule '注明涉及的 harness 与资产归属层级（harness 级 / tooling 级 / project 级）')
    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'specs' -Rule '每条需求 MUST 使用 RFC 2119 关键词（SHALL/MUST/SHOULD/MAY）')
    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'design' -Rule '必须包含至少一条 ADR（Context / Decision / Alternatives considered / Rationale / Consequences）')
    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'tasks' -Rule '每个任务 MUST 为 2–5 分钟认知粒度')
    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'plan' -Rule '每个 Task MUST 包含 Files / Interfaces / TDD 步骤 / Run 与 Expected')
    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'apply' -Rule 'TDD 铁律：没有先失败的测试，绝不编写生产代码')
    [void](Ensure-RuleKey -ConfigPath $ConfigPath -Key 'verify-report' -Rule '必须执行一次冷上下文代码盲审，Critical 与 Important 必须为 0')
}

function Confirm-OpenSpecSchema {
    param([string]$TargetRoot)

    $path = Join-Rel $TargetRoot 'openspec/config.yaml'

    if (-not (Test-Path -LiteralPath $path)) {
        if ($DryRun) {
            Write-Info 'would create openspec/config.yaml (schema: onepress-v26)'
            return
        }
        $dir = Split-Path -Parent $path
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        [System.IO.File]::WriteAllText($path, $script:OpenSpecConfigTemplate, $script:Utf8NoBom)
        Write-Ok 'openspec/config.yaml（新建，schema=onepress-v26）'
        return
    }

    $text = [System.IO.File]::ReadAllText($path, $script:Utf8NoBom)
    # 注意 $ 在 .NET 里只落在 \n 之前，CRLF 文件必须用 \r? 吃掉回车，否则整行匹配失败
    $match = [regex]::Match($text, '(?m)^\uFEFF?schema:[ \t]*(?<v>\S*)[ \t]*(?<eol>\r?)$')
    if (-not $match.Success) {
        Write-Warn 'openspec/config.yaml 未找到顶层 schema 行，未改动'
        return
    }

    $current = $match.Groups['v'].Value
    if ($current -eq 'onepress-v26') {
        if ($text -notmatch '(?m)^rules:[ \t]*\r?$' -and $text -match '(?m)^[ \t]+rules:[ \t]*\r?$') {
            if ($DryRun) {
                Write-Info 'would migrate openspec/config.yaml rules: nested(context) -> top-level'
                return
            }
            if (Migrate-NestedRules -ConfigPath $path) {
                Write-Ok 'openspec/config.yaml rules: nested(context) → top-level'
            }
        } else {
            Write-Ok 'openspec/config.yaml schema=onepress-v26'
        }
        if (-not $DryRun) {
            Ensure-RuleKeys -ConfigPath $path
        }
        return
    }

    if ($DryRun) {
        Write-Info "would set openspec/config.yaml schema: $current -> onepress-v26"
        return
    }

    $eol = $match.Groups['eol'].Value
    $updated = $text.Remove($match.Index, $match.Length).Insert($match.Index, 'schema: onepress-v26' + $eol)
    [System.IO.File]::WriteAllText($path, $updated, $script:Utf8NoBom)
    Write-Ok "openspec/config.yaml schema: $current → onepress-v26（保留原换行与其余字段）"
}

# 缺失才补齐 lifecycle actions（6 个动作 + 1 个 postdeploy 触发器）；已有 lifecycle 一律保持原样。
function Ensure-LifecycleActions {
    param([string]$PackRoot, [string]$TargetRoot)

    $cfg = Join-Rel $TargetRoot 'openspec/config.yaml'
    if (-not (Test-Path -LiteralPath $cfg)) { return }
    $snippetPath = Join-Rel $PackRoot 'scripts/onepress-lifecycle.yaml'
    if (-not (Test-Path -LiteralPath $snippetPath)) {
        Write-Warn 'pack/scripts/onepress-lifecycle.yaml 缺失，跳过 lifecycle 合并'
        return
    }

    $text = [System.IO.File]::ReadAllText($cfg, $script:Utf8NoBom)
    if ($text -match '(?m)^lifecycle:[ \t]*\r?$') {
        Write-Info 'openspec/config.yaml lifecycle actions ... OK'
        return
    }
    if ($DryRun) {
        Write-Info 'would merge openspec/config.yaml lifecycle actions (6+1)'
        return
    }

    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $snippet = [System.IO.File]::ReadAllText($snippetPath, $script:Utf8NoBom)
    $snippet = $snippet -replace "`r`n", "`n"
    if (-not $text.EndsWith("`n")) { $text += $nl }
    $merged = $text + $nl + ($snippet -replace "`n", $nl)
    [System.IO.File]::WriteAllText($cfg, $merged, $script:Utf8NoBom)
    Write-Ok 'openspec/config.yaml lifecycle actions（6 个动作 + 1 个 postdeploy 触发器）'
}

function Test-SkillsComplete {
    param([string]$TargetRoot)

    foreach ($slug in $script:SkillSlugs) {
        $rel = ".agents/skills/openspec-$slug/SKILL.md"
        if (-not (Test-Path -LiteralPath (Join-Rel $TargetRoot $rel))) { return $false }
    }
    return $true
}

function Ensure-Skills {
    param([string]$TargetRoot, [string]$ToolsCsv)

    if (Test-SkillsComplete $TargetRoot) {
        Write-Info '.agents/skills/openspec-*（12 个）齐全'
        return
    }

    if ($NoInit) {
        Write-Warn '.agents/skills 不完整且指定了 -NoInit：技能将`"存在但永不加载`"，需手动 openspec init 后重跑'
        return
    }

    if ($DryRun) {
        Write-Info "would run: openspec init --tools $ToolsCsv --no-animation"
        return
    }

    Push-Location -LiteralPath $TargetRoot
    $logPath = Join-Path ([System.IO.Path]::GetTempPath()) ('onepress-init-' + [Guid]::NewGuid().ToString('N').Substring(0, 6) + '.log')
    $previousEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        # openspec 会把 node 警告写到 stderr；在 Stop 策略下会被当成终止错误，故整体重定向到文件
        & openspec init --tools $ToolsCsv --no-animation *> $logPath
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousEap
        Pop-Location
    }

    $output = ''
    if (Test-Path -LiteralPath $logPath) {
        $output = (Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue)
        Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue
    }

    if ($code -ne 0) {
        $summary = ([string]$output).Trim()
        Write-Warn "openspec init 失败（exit $code）：$summary"
        return
    }

    if (Test-SkillsComplete $TargetRoot) {
        Write-Ok 'openspec init 生成 .agents/skills/openspec-*（12 个）'
    } else {
        Write-Warn '.agents/skills 仍不完整，请检查 openspec init 输出'
    }
}

function Remove-LegacyCommands {
    param([string]$TargetRoot, [string]$HarnessDir, $ModifiedFiles)

    if ($HarnessDir -eq '.qoder') {
        $opsxDir = Join-Path (Join-Path $TargetRoot '.qoder') 'commands/opsx'
        if (-not (Test-Path -LiteralPath $opsxDir)) { return }
        foreach ($file in @(Get-ChildItem -LiteralPath $opsxDir -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
            $rel = ".qoder/commands/opsx/$($file.Name)"
            if ($ModifiedFiles -and $ModifiedFiles.ContainsKey($rel)) {
                Write-Warn "保留未提交修改，不清理 1.x 命令：$rel"
                continue
            }
            if ($DryRun) {
                Write-Info "would remove legacy $rel"
                continue
            }
            Remove-Item -LiteralPath $file.FullName -Force
            Write-Info "清理 1.x 命令：$rel"
        }
        if (-not $DryRun) { Remove-Item -LiteralPath $opsxDir -Force -ErrorAction SilentlyContinue }
        return
    }

    foreach ($name in @('opsx-new.md', 'opsx-apply.md', 'opsx-verify.md', 'opsx-review.md')) {
        $rel = "$HarnessDir/commands/$name"
        $path = Join-Rel $TargetRoot $rel
        if (-not (Test-Path -LiteralPath $path)) { continue }
        if ($ModifiedFiles -and $ModifiedFiles.ContainsKey($rel)) {
            Write-Warn "保留未提交修改，不清理 1.x 命令：$rel"
            continue
        }
        if ($DryRun) {
            Write-Info "would remove legacy $rel"
            continue
        }
        Remove-Item -LiteralPath $path -Force
        Write-Info "清理 1.x 命令：$rel"
    }
}

function Initialize-UiComponents {
    param([string]$TargetRoot)

    $rel = 'docs/ui-components.md'
    $path = Join-Rel $TargetRoot $rel

    if (Test-Path -LiteralPath $path) {
        $head = [System.IO.File]::ReadAllText($path, $script:Utf8NoBom)
        if ($head -notmatch '(?m)^\|.*适用骨架') {
            Write-Warn "$rel 为旧版表结构（缺「适用骨架」列），建议手工迁移表头为："
            Write-Info '  | 组件名称 | 路径 | 适用骨架 (Archetype) | 核心 Props 签名 |'
        }
        Write-Skip "$rel（已存在，Protect Local 不覆盖）"
        # 已存在也必须记入 lock：generated 资产不因重装而从受管清单里消失。
        [void]$script:LockFiles.Add($rel)
        return
    }

    if ($DryRun) {
        Write-Info "would create $rel"
        [void]$script:Written.Add($rel)
        [void]$script:LockFiles.Add($rel)
        return
    }

    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($path, ($script:UiComponentsTemplate + "`n"), $script:Utf8NoBom)
    Write-Ok "$rel（首装初始化）"
    [void]$script:Written.Add($rel)
    [void]$script:LockFiles.Add($rel)
}

function Read-Lock {
    param([string]$TargetRoot)
    $path = Join-Path $TargetRoot 'onePress.lock'
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        Write-Warn 'onePress.lock 无法解析，按全新安装处理（项目级资产仍受保护）'
        return $null
    }
}

function Remove-StaleFiles {
    param(
        [string]$TargetRoot,
        $OldLock,
        [hashtable]$HarnessSet,
        [hashtable]$WillWrite,
        [hashtable]$GitStatus
    )

    if (-not $OldLock -or -not $OldLock.files) { return }

    foreach ($rel in @($OldLock.files)) {
        $text = [string]$rel
        if (-not $text) { continue }

        # 本次仍会写入的文件由 Copy-PackFile 负责覆盖，绝不能在这里先删
        if ($WillWrite.ContainsKey($text)) { continue }

        $isOpenCode = $text -like '.opencode/*'
        $isQoder = $text -like '.qoder/*'
        $isTrae = $text -like '.trae/*'
        $isCursor = $text -like '.cursor/*'
        if ($isOpenCode -and -not $HarnessSet.opencode) { continue }
        if ($isQoder -and -not $HarnessSet.qoder) { continue }
        if ($isTrae -and -not $HarnessSet.trae) { continue }
        if ($isCursor -and -not $HarnessSet.cursor) { continue }
        if ($text -like 'docs/*' -or $text -like 'openspec/changes/*') { continue }

        $path = Join-Rel $TargetRoot $text
        if (-not (Test-Path -LiteralPath $path)) { continue }

        if ($GitStatus -and $GitStatus.modified.ContainsKey($text)) {
            Write-Warn "保留未提交修改，不清理：$text"
            continue
        }

        if ($DryRun) {
            Write-Info "would remove stale $text"
            continue
        }
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        Write-Info "清理旧版本残留：$text"
    }
}

function Remove-CursorFallback {
    param(
        [string]$TargetRoot,
        $OldLock,
        [hashtable]$HarnessSet,
        [hashtable]$GitStatus
    )

    if (-not $OldLock -or -not $OldLock.files -or -not $HarnessSet.cursor -or -not $script:CursorSharedSkills) { return }
    foreach ($rel in @($OldLock.files)) {
        $text = [string]$rel
        if ($text -notlike '.cursor/skills/onepress-otest/*') { continue }
        $path = Join-Rel $TargetRoot $text
        if (-not (Test-Path -LiteralPath $path)) { continue }
        if ($GitStatus -and $GitStatus.modified.ContainsKey($text)) {
            Write-Warn "保留未提交修改，不清理 Cursor 回退：$text"
            continue
        }
        if ($DryRun) {
            Write-Info "would remove Cursor fallback $text"
            continue
        }
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        Write-Info "清理 Cursor 回退投影：$text"
    }
}

function Get-ExpectedFiles {
    param([string]$PackRoot, [string]$TargetRoot, [hashtable]$HarnessSet)

    $planPath = Join-Rel $PackRoot 'install-plan.tsv'
    if (-not (Test-Path -LiteralPath $planPath)) { return @() }

    $active = @('harness:all', 'tooling', 'project-generated')
    foreach ($h in @('qoder', 'opencode', 'trae', 'cursor')) {
        if ($HarnessSet.$h) { $active += ('harness:' + $h) }
    }

    $sharedSkillExists = Test-Path -LiteralPath (Join-Rel $TargetRoot '.agents/skills/onepress-otest/SKILL.md')
    $out = New-Object System.Collections.ArrayList
    foreach ($line in (Get-Content -LiteralPath $planPath -Encoding UTF8)) {
        if ($line.StartsWith('#')) { continue }
        $cells = $line.Split("`t")
        if ($cells.Count -ne 3) { continue }
        if ($HarnessSet.cursor -and $script:CursorSharedSkills -and $sharedSkillExists -and $cells[2] -like '.cursor/skills/onepress-otest/*') { continue }
        if ($active -contains $cells[0] -and -not $script:UserProtected.ContainsKey($cells[2])) { [void]$out.Add($cells[2]) }
    }
    return $out.ToArray()
}

function Write-LockFile {
    param([string]$TargetRoot, [string]$Version, [hashtable]$HarnessSet, [string]$PackRoot)

    $lock = [ordered]@{
        version         = $Version
        installedAt     = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
        harnesses       = [ordered]@{
            qoder    = [bool]$HarnessSet.qoder
            opencode = [bool]$HarnessSet.opencode
            trae     = [bool]$HarnessSet.trae
            cursor   = [bool]$HarnessSet.cursor
        }
        protectedAssets = @('docs/ui-components.md', 'openspec/changes/')
        files           = @(Get-ExpectedFiles -PackRoot $PackRoot -TargetRoot $TargetRoot -HarnessSet $HarnessSet | Sort-Object -Unique)
    }

    $json = ($lock | ConvertTo-Json -Depth 5) + "`n"

    if ($DryRun) {
        Write-Info 'would write onePress.lock'
        return
    }

    [System.IO.File]::WriteAllText((Join-Path $TargetRoot 'onePress.lock'), $json, $script:Utf8NoBom)
    Write-Ok 'onePress.lock'
}

function Test-SkillHarness {
    param([string]$TargetRoot, [string]$HarnessDir, [string]$Version)

    $skill = Join-Rel $TargetRoot "$HarnessDir/skills/onepress-discipline/SKILL.md"
    if (Test-Path -LiteralPath $skill) {
        $skillText = [System.IO.File]::ReadAllText($skill, $script:Utf8NoBom)
        if ($skillText -notmatch ('onepress-version:\s*"' + [regex]::Escape($Version) + '"')) {
            Write-Fail "$HarnessDir/skills/onepress-discipline/SKILL.md 缺少 onepress-version: `"$Version`""
        }
        foreach ($rule in @('ui-spec.md', 'ui_change', 'sandbox-preview', '44×44', 'prefers-reduced-motion', '四态', '无障碍', '防呆', 'RED', 'GREEN', 'REFACTOR', 'verification-evidence', 'Root-Cause', 'Critical')) {
            if ($skillText -notmatch $rule) { Write-Fail "$HarnessDir/skills/onepress-discipline/SKILL.md 缺少铁律关键词：$rule" }
        }
    }
}

function Test-SkillsMount {
    param([string]$TargetRoot, [hashtable]$HarnessSet)

    $count = 0
    foreach ($slug in $script:SkillSlugs) {
        $rel = ".agents/skills/openspec-$slug/SKILL.md"
        $path = Join-Rel $TargetRoot $rel
        if (-not (Test-Path -LiteralPath $path)) { Write-Fail "缺失技能文件：$rel"; continue }
        $text = [System.IO.File]::ReadAllText($path, $script:Utf8NoBom)
        if ($text -notmatch 'onepress-discipline') { Write-Fail "未挂载技能引用：$rel" }
        $count++
    }
    if ($count -eq $script:SkillSlugs.Count) {
        Write-Ok ".agents/skills 挂载面：$count/$($script:SkillSlugs.Count) 技能含引用行"
    }

    if ($HarnessSet.qoder) {
        $opsxDir = Join-Path (Join-Path $TargetRoot '.qoder') 'commands/opsx'
        if (Test-Path -LiteralPath $opsxDir) {
            foreach ($file in @(Get-ChildItem -LiteralPath $opsxDir -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
                $rel = ".qoder/commands/opsx/$($file.Name)"
                if ($gitStatus.modified.ContainsKey($rel)) { Write-Skip "$rel（未提交修改，受保护保留，不计入失败）" }
                else { Write-Fail "1.x 命令残留：$rel" }
            }
        }
    }

    foreach ($h in @('.trae', '.cursor', '.opencode')) {
        $enabled = switch ($h) {
            '.trae' { $HarnessSet.trae }
            '.cursor' { $HarnessSet.cursor }
            '.opencode' { $HarnessSet.opencode }
        }
        if (-not $enabled) { continue }
        foreach ($name in @('opsx-new.md', 'opsx-apply.md', 'opsx-verify.md', 'opsx-review.md')) {
            $rel = "$h/commands/$name"
            if (-not (Test-Path -LiteralPath (Join-Rel $TargetRoot $rel))) { continue }
            if ($gitStatus.modified.ContainsKey($rel)) { Write-Skip "$rel（未提交修改，受保护保留，不计入失败）" }
            else { Write-Fail "1.x 命令残留：$rel" }
        }
    }
}

function Probe-UiUx {
    param([string]$TargetRoot, [string]$Mode, [string]$Scope)

    $hasSkill = $false
    foreach ($d in @('.qoder/skills', '.opencode/skills', '.trae/skills', '.cursor/skills')) {
        if (Test-Path -LiteralPath (Join-Rel $TargetRoot "$d/ui-ux-pro-max/scripts/search.py")) { $hasSkill = $true; break }
    }

    if ($Mode -ne 'install') {
        if ($hasSkill) { Write-Info 'ui-ux-pro-max：SKIP (already installed)' }
        else { Write-Info 'ui-ux-pro-max：SKIP' }
        return
    }

    $hasPy = $null -ne (Get-Command python3 -ErrorAction SilentlyContinue)
    if ($hasPy -and $hasSkill) {
        Write-Info 'ui-ux-pro-max：INSTALL (already installed)'
        return
    }

    if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
        Write-Info 'ui-ux-pro-max：SKIP (npm not found)'
        return
    }
    $npmCode = 1
    try { & npm install -g ui-ux-pro-max-cli *> $null; $npmCode = $LASTEXITCODE } catch { $npmCode = 1 }
    if ($npmCode -ne 0) {
        Write-Info 'ui-ux-pro-max：SKIP (npm install failed)'
        return
    }
    if (-not (Get-Command uipro -ErrorAction SilentlyContinue)) {
        Write-Info 'ui-ux-pro-max：SKIP (uipro not found)'
        return
    }
    foreach ($h in ($Scope -split '\+')) {
        $initCode = 1
        Push-Location $TargetRoot
        try { & uipro init --ai $h --offline *> $null; $initCode = $LASTEXITCODE } catch { $initCode = 1 } finally { Pop-Location }
        if ($initCode -ne 0) {
            Write-Info "ui-ux-pro-max：SKIP (uipro init failed: $h)"
            return
        }
    }
    Write-Info 'ui-ux-pro-max：INSTALL'
}

function Test-Acceptance {
    param([string]$PackRoot, [string]$TargetRoot, [hashtable]$HarnessSet, [string]$Version)

    Write-Step '④ 验收自检'

    $schemaDir = Join-Rel $TargetRoot 'openspec/schemas/onepress-v26'
    $schemaCount = 0
    if (Test-Path -LiteralPath $schemaDir) {
        $schemaCount = @(Get-ChildItem -LiteralPath $schemaDir -Recurse -File).Count
    }
    $schemaExpected = @(Get-PlanRows -PackRoot $PackRoot -HarnessSet $HarnessSet -Phase 'all' |
        Where-Object { $_.Target -like 'openspec/schemas/onepress-v26/*' }).Count
    if ($schemaCount -eq $schemaExpected) { Write-Ok "openspec/schemas/onepress-v26 共 $schemaExpected 文件（含 ui-spec.md / review.md / review-rubric.md / verification.md / code-reviewer.md）" }
    else { Write-Fail "openspec/schemas/onepress-v26 文件数应为 $schemaExpected，实际 $schemaCount" }

    $schemaYaml = Join-Rel $TargetRoot 'openspec/schemas/onepress-v26/schema.yaml'
    if (Test-Path -LiteralPath $schemaYaml) {
        $schemaText = [System.IO.File]::ReadAllText($schemaYaml, $script:Utf8NoBom)
        $fallbackCount = ([regex]::Matches($schemaText, 'SKILL FALLBACK')).Count
        if ($fallbackCount -ge 4) {
            Write-Ok "schema.yaml 技能兜底：$fallbackCount 处 SKILL FALLBACK"
        } else {
            Write-Fail "schema.yaml 只有 $fallbackCount 处 SKILL FALLBACK（brainstorm/plan/apply/finalize 应各 1 处）"
        }
        if ($schemaText -notmatch 'onepress-plan-lint\.sh') {
            Write-Fail 'schema.yaml plan 指令未引用 onepress-plan-lint.sh'
        }
        if ($schemaText -notmatch 'onepress-evidence-lint\.sh') {
            Write-Fail 'schema.yaml verify-report 指令未引用 onepress-evidence-lint.sh'
        }
        if ($schemaText -notmatch 'id: verify-report') {
            Write-Fail 'schema.yaml 缺少 verify-report 工件'
        }
        if ($schemaText -match 'id: review') {
            Write-Fail 'schema.yaml 仍含已退役的 review 工件'
        }
        if ($schemaText -notmatch 'Execution: OpenSpec apply') {
            Write-Fail 'schema.yaml plan 指令缺少 Execution: OpenSpec apply 适配'
        }
    }

    $planTemplate = Join-Rel $TargetRoot 'openspec/schemas/onepress-v26/templates/plan.md'
    if (Test-Path -LiteralPath $planTemplate) {
        $planText = [System.IO.File]::ReadAllText($planTemplate, $script:Utf8NoBom)
        $planKeywords = @('**Spec:**', '## Global Constraints', '## Review Focus', '## Evidence Map', '## File Structure', '**Files:**', '**Interfaces:**', '## Self-Review')
        $planMissing = @($planKeywords | Where-Object { $planText -notmatch [regex]::Escape($_) })
        if ($planMissing.Count -eq 0) {
            Write-Ok 'plan.md 模板结构完整（Spec/Constraints/Review Focus/Evidence Map/File Structure/Files/Interfaces/Self-Review）'
        } else {
            Write-Fail "plan.md 模板缺少：$($planMissing -join ', ')"
        }
    }

    $plan = Get-PlanRows -PackRoot $PackRoot -HarnessSet $HarnessSet -Phase 'all'
    foreach ($item in $plan) {
        $dstPath = Join-Rel $TargetRoot $item.Target
        $srcPath = Join-Rel $PackRoot $item.Source
        if ($script:Protected.ContainsKey($item.Target)) {
            Write-Skip "$($item.Target)（受保护跳过，不计入失败）"
            continue
        }
        if (-not (Test-Path -LiteralPath $dstPath)) {
            Write-Fail "缺失目标文件：$($item.Target)"
            continue
        }
        $srcHash = (Get-FileHash -LiteralPath $srcPath -Algorithm SHA256).Hash
        $dstHash = (Get-FileHash -LiteralPath $dstPath -Algorithm SHA256).Hash
        if ($srcHash -ne $dstHash) { Write-Fail "内容不一致：$($item.Target)" }
    }

    if ($HarnessSet.qoder) { Test-SkillHarness -TargetRoot $TargetRoot -HarnessDir '.qoder' -Version $Version }
    if ($HarnessSet.trae) { Test-SkillHarness -TargetRoot $TargetRoot -HarnessDir '.trae' -Version $Version }
    if ($HarnessSet.cursor) { Test-SkillHarness -TargetRoot $TargetRoot -HarnessDir '.cursor' -Version $Version }

    # 退役入口不得复活：one.md / o.md 不应出现在任何已启用 harness 下。
    foreach ($h in @('.qoder', '.opencode', '.trae', '.cursor')) {
        $enabled = switch ($h) {
            '.qoder' { $HarnessSet.qoder }
            '.opencode' { $HarnessSet.opencode }
            '.trae' { $HarnessSet.trae }
            '.cursor' { $HarnessSet.cursor }
        }
        if (-not $enabled) { continue }
        foreach ($name in @('one.md', 'o.md')) {
            $rel = "$h/commands/$name"
            if (Test-Path -LiteralPath (Join-Rel $TargetRoot $rel)) { Write-Fail "退役入口仍在：$rel" }
        }
    }

    $cmdChecks = Get-PlanRows -PackRoot $PackRoot -HarnessSet $HarnessSet -Phase 'commands'
    foreach ($c in $cmdChecks) {
        $dst = Join-Rel $TargetRoot $c.Target
        $src = Join-Rel $PackRoot $c.Source
        if (-not (Test-Path -LiteralPath $dst)) { Write-Fail "缺失目标文件：$($c.Target)" ; continue }
        if ((Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $dst -Algorithm SHA256).Hash) {
            Write-Fail "内容不一致：$($c.Target)"
        }
    }

    if ($HarnessSet.opencode) {
        $json = Join-Rel $TargetRoot '.opencode/opencode.json'
        if (Test-Path -LiteralPath $json) {
            try { Get-Content -LiteralPath $json -Raw -Encoding UTF8 | ConvertFrom-Json | Out-Null }
            catch { Write-Fail '.opencode/opencode.json 不是合法 JSON' }
        }
        $ocSkill = Join-Rel $TargetRoot '.opencode/skills/superpowers-tdd/SKILL.md'
        if (Test-Path -LiteralPath $ocSkill) {
            $ocText = [System.IO.File]::ReadAllText($ocSkill, $script:Utf8NoBom)
            if ($ocText -notmatch ('onepress-version:\s*"' + [regex]::Escape($Version) + '"')) {
                Write-Fail ".opencode/skills/superpowers-tdd/SKILL.md 缺少 onepress-version: `"$Version`""
            }
        }
    }

    if ($HarnessSet.qoder -or $HarnessSet.opencode -or $HarnessSet.trae -or $HarnessSet.cursor) {
        Test-SkillsMount -TargetRoot $TargetRoot -HarnessSet $HarnessSet
    }

    $configPath = Join-Rel $TargetRoot 'openspec/config.yaml'
    if (Test-Path -LiteralPath $configPath) {
        $configText = [System.IO.File]::ReadAllText($configPath, $script:Utf8NoBom)
        if ($configText -notmatch '(?m)^\uFEFF?schema:[ \t]*onepress-v26[ \t]*\r?$') {
            Write-Fail 'openspec/config.yaml 的 schema 不是 onepress-v26（工件序列 brainstorm→…→plan→apply→verify-report→verify→finalize 不可用）'
        } else {
            Write-Ok 'openspec/config.yaml schema=onepress-v26'
        }
        if ($configText -notmatch '(?m)^rules:[ \t]*\r?$') {
            Write-Fail 'openspec/config.yaml 缺少顶层 rules（规则不会按工件注入）'
        } else {
            $missingKeys = @()
            foreach ($key in @('proposal', 'specs', 'design', 'tasks', 'plan', 'apply', 'verify-report')) {
                if ($configText -notmatch "(?m)^  $([regex]::Escape($key)):[ \t]*\r?$") { $missingKeys += $key }
            }
            if ($missingKeys.Count -eq 0) {
                Write-Ok 'openspec/config.yaml 顶层 rules 七键齐全'
            } else {
                Write-Fail "openspec/config.yaml 顶层 rules 缺少：$($missingKeys -join ', ')"
            }
        }
        if ($configText -notmatch '(?m)^lifecycle:[ \t]*\r?$') {
            Write-Fail 'openspec/config.yaml 缺少 lifecycle（6 个动作 + 1 个 postdeploy 触发器）'
        } else {
            $actionCount = ([regex]::Matches($configText, '(?m)^      title:')).Count
            $triggerCount = ([regex]::Matches($configText, '(?m)^    - on:')).Count
            if ($actionCount -ge 6 -and $triggerCount -ge 7) {
                Write-Ok "openspec/config.yaml lifecycle actions（$actionCount 动作 / $triggerCount 触发器）"
            } else {
                Write-Fail "openspec/config.yaml lifecycle 不完整（$actionCount 动作 / $triggerCount 触发器，应为 6 / 7）"
            }
        }
    } else {
        Write-Fail 'openspec/config.yaml 缺失（安装器应已创建）'
    }

    $lockPath = Join-Path $TargetRoot 'onePress.lock'
    if (Test-Path -LiteralPath $lockPath) {
        try {
            $lock = Get-Content -LiteralPath $lockPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($lock.version -ne $Version) { Write-Fail "lock version 应为 $Version，实际 $($lock.version)" }
            if ([bool]$lock.harnesses.qoder -ne [bool]$HarnessSet.qoder) { Write-Fail 'lock.harnesses.qoder 与安装范围不一致' }
            if ([bool]$lock.harnesses.opencode -ne [bool]$HarnessSet.opencode) { Write-Fail 'lock.harnesses.opencode 与安装范围不一致' }
            if ([bool]$lock.harnesses.trae -ne [bool]$HarnessSet.trae) { Write-Fail 'lock.harnesses.trae 与安装范围不一致' }
            if ([bool]$lock.harnesses.cursor -ne [bool]$HarnessSet.cursor) { Write-Fail 'lock.harnesses.cursor 与安装范围不一致' }
            if (@($lock.files | Where-Object { $_ -like '.agents/skills/openspec-*' }).Count -gt 0) {
                Write-Fail 'onePress.lock 不应记录 .agents/skills/openspec-* 文件'
            }
            # 2.6：lock.files 必须与 install-plan.tsv 派生集双向一致（多/少均 FAIL）。
            $lockActual = @($lock.files | Sort-Object -Unique)
            $lockExpected = @(Get-ExpectedFiles -PackRoot $PackRoot -TargetRoot $TargetRoot -HarnessSet $HarnessSet | Sort-Object -Unique)
            $lockExtra = @($lockActual | Where-Object { $lockExpected -notcontains $_ })
            $lockMissing = @($lockExpected | Where-Object { $lockActual -notcontains $_ })
            if ($lockExtra.Count -eq 0 -and $lockMissing.Count -eq 0) {
                Write-Ok 'lock/files 与 install-plan 派生集一致'
            } else {
                Write-Fail ("lock/files 与派生集不一致：多出[{0}] 缺失[{1}]" -f (($lockExtra | Select-Object -First 3) -join ' '), (($lockMissing | Select-Object -First 3) -join ' '))
            }
        } catch {
            Write-Fail 'onePress.lock 无法解析'
        }
    } else {
        Write-Fail 'onePress.lock 缺失'
    }

    if ($script:Failures.Count -eq 0) { Write-Ok '全部验收项通过' }
}

# ---------------------------------------------------------------- main

Write-Host ''
Write-Host 'onePress 安装器' -ForegroundColor Cyan

Write-Step '① 前置检查'

$targetRoot = if ($Target) { [System.IO.Path]::GetFullPath($Target) } else { (Get-Location).Path }
if (-not (Test-Path -LiteralPath $targetRoot)) { Stop-Install "目标目录不存在：$targetRoot" }
if (-not (Test-Path -LiteralPath (Join-Path $targetRoot '.git'))) {
    Write-Warn '目标目录不是 git 仓库（无 .git/）：本地未提交修改保护将不可用'
}

$packRoot = Resolve-PackSource -Path $Source
$version = (Get-Content -LiteralPath (Join-Path $packRoot 'VERSION') -Raw -Encoding UTF8).Trim()
$planPath = Join-Rel $packRoot 'install-plan.tsv'
if (-not (Test-Path -LiteralPath $planPath)) { Stop-Install 'install-plan.tsv 缺失（pack 不完整）' }
Test-PlanFile -Path $planPath
Write-Info "模板包：$packRoot（v$version）"
Write-Info "目标仓库：$targetRoot"

Check-OpenSpecVersion

$harnessSet = Resolve-Harness -Choice $Harness -TargetRoot $targetRoot -AssumeYes:$Yes
$scope = (@('qoder', 'opencode', 'trae', 'cursor') | Where-Object { $harnessSet[$_] }) -join '+'
Write-Ok "安装范围 harnesses：$scope"

$oldLock = Read-Lock -TargetRoot $targetRoot
$installKind = if ($oldLock) {
    if ($oldLock.version -eq $version) { '重装（同版本幂等）' } else { "升级（$($oldLock.version) → $version）" }
} else { '全新安装' }
Write-Info "安装类型：$installKind"

# -ReconcileLock：只重写 onePress.lock，不写资产、不做挂载、不跑 openspec init。
if ($ReconcileLock) {
    if ($DryRun) {
        Write-Info "would reconcile onePress.lock ($((Get-ExpectedFiles -PackRoot $packRoot -TargetRoot $targetRoot -HarnessSet $harnessSet).Count) entries)"
    }
    else {
        Write-LockFile -TargetRoot $targetRoot -Version $version -HarnessSet $harnessSet -PackRoot $packRoot
        Write-Info 'lock reconciled (no files written)'
    }
    exit 0
}

$gitStatus = Get-GitStatusPaths -TargetRoot $targetRoot
$managedFiles = @{}
if ($oldLock -and $oldLock.files) {
    foreach ($file in @($oldLock.files)) {
        if ($file) { $managedFiles[[string]$file] = $true }
    }
}
# .ps1 对等实现随包安装并记入 lock；未跟踪旧文件仍必须可被刷新。
foreach ($row in (Get-PlanRows -PackRoot $packRoot -HarnessSet $harnessSet -Phase 'all')) {
    if ($row.Target -like 'scripts/*.ps1') { $managedFiles[[string]$row.Target] = $true }
}
if ($gitStatus.modified.Count -gt 0) {
    Write-Warn "检测到 $($gitStatus.modified.Count) 个已跟踪文件存在未提交修改，命中的 harness 文件将被跳过"
}

Write-Step '② 分层安装'

# 清理旧版 onePress 技能与退役路径：必须在任何写入之前，且用包内脚本（目标仓库可能尚无副本）。
$pruneHarnesses = @()
foreach ($h in @('qoder', 'opencode', 'trae', 'cursor')) {
    if ($harnessSet.$h) { $pruneHarnesses += $h }
}
$pruneScript = Join-Path $packRoot 'scripts/onepress-skills-prune.ps1'
if ((Test-Path -LiteralPath $pruneScript) -and $pruneHarnesses.Count -gt 0) {
    $pruneArgs = @('-NoProfile', '-File', $pruneScript,
        '-Root', $targetRoot, '-Version', $version,
        '-Harness', ($pruneHarnesses -join ','))
    if ($DryRun) { $pruneArgs += '-DryRun' }
    # 用当前宿主执行，兼容仅有 Windows PowerShell 5.1 的机器（不硬依赖 pwsh）。
    $hostExe = (Get-Process -Id $PID).Path
    if (-not $hostExe) { $hostExe = 'pwsh' }
    try {
        & $hostExe @pruneArgs
        if ($LASTEXITCODE -ne 0) { Write-Warn '技能清理阶段未完成，继续安装' }
    }
    catch {
        Write-Warn "技能清理阶段未能执行：$($_.Exception.Message)"
    }
}

$plan = Get-PlanRows -PackRoot $packRoot -HarnessSet $harnessSet -Phase 'pre'
$willWrite = @{}
foreach ($item in $plan) { $willWrite[$item.Target] = $true }

$commandPlan = Get-PlanRows -PackRoot $packRoot -HarnessSet $harnessSet -Phase 'commands'
foreach ($item in $commandPlan) { $willWrite[$item.Target] = $true }

if ($oldLock) {
    Remove-StaleFiles -TargetRoot $targetRoot -OldLock $oldLock -HarnessSet $harnessSet -WillWrite $willWrite -GitStatus $gitStatus
    Remove-CursorFallback -TargetRoot $targetRoot -OldLock $oldLock -HarnessSet $harnessSet -GitStatus $gitStatus
}

foreach ($item in $plan) {
    Copy-PackFile -PackRoot $packRoot -TargetRoot $targetRoot -GitStatus $gitStatus -ManagedFiles $managedFiles -Item $item
}

Initialize-UiComponents -TargetRoot $targetRoot

Confirm-OpenSpecSchema -TargetRoot $targetRoot
Ensure-LifecycleActions -PackRoot $packRoot -TargetRoot $targetRoot

$toolsCsv = (@('qoder', 'opencode', 'trae', 'cursor') | Where-Object { $harnessSet[$_] }) -join ','
Ensure-Skills -TargetRoot $targetRoot -ToolsCsv $toolsCsv

if ($harnessSet.qoder) {
    Remove-LegacyCommands -TargetRoot $targetRoot -HarnessDir '.qoder' -ModifiedFiles $gitStatus.modified
    foreach ($item in $commandPlan) {
        if ($item.Target -like '.qoder/*') { Copy-PackFile -PackRoot $packRoot -TargetRoot $targetRoot -GitStatus $gitStatus -ManagedFiles $managedFiles -Item $item }
    }
}

if ($harnessSet.trae) {
    Remove-LegacyCommands -TargetRoot $targetRoot -HarnessDir '.trae' -ModifiedFiles $gitStatus.modified
    foreach ($item in $commandPlan) {
        if ($item.Target -like '.trae/*') { Copy-PackFile -PackRoot $packRoot -TargetRoot $targetRoot -GitStatus $gitStatus -ManagedFiles $managedFiles -Item $item }
    }
}

if ($harnessSet.cursor) {
    Remove-LegacyCommands -TargetRoot $targetRoot -HarnessDir '.cursor' -ModifiedFiles $gitStatus.modified
    foreach ($item in $commandPlan) {
        if ($item.Target -like '.cursor/*') { Copy-PackFile -PackRoot $packRoot -TargetRoot $targetRoot -GitStatus $gitStatus -ManagedFiles $managedFiles -Item $item }
    }
}

if ($harnessSet.opencode) {
    Remove-LegacyCommands -TargetRoot $targetRoot -HarnessDir '.opencode' -ModifiedFiles $gitStatus.modified
    foreach ($item in $commandPlan) {
        if ($item.Target -like '.opencode/*') { Copy-PackFile -PackRoot $packRoot -TargetRoot $targetRoot -GitStatus $gitStatus -ManagedFiles $managedFiles -Item $item }
    }
}

if ($toolsCsv) {
    Mount-SkillReference -TargetRoot $targetRoot -GitStatus $gitStatus
}

Write-Step '③ 写入 onePress.lock'
Write-LockFile -TargetRoot $targetRoot -Version $version -HarnessSet $harnessSet -PackRoot $packRoot

if (-not $DryRun) { Test-Acceptance -PackRoot $packRoot -TargetRoot $targetRoot -HarnessSet $harnessSet -Version $version }

Write-Step '⑤ 可选增强层探测'
Probe-UiUx -TargetRoot $targetRoot -Mode $UiUxProMax -Scope $scope

Write-Step '⑥ 报告'
Write-Info "安装范围：harnesses: $scope"
Write-Info "安装类型：$installKind"
Write-Info "写入 $($script:Written.Count) 项，跳过 $($script:Skipped.Count) 项，失败 $($script:Failures.Count) 项"

if ($script:Skipped.Count -gt 0) {
    Write-Host '   跳过项：' -ForegroundColor Yellow
    foreach ($item in $script:Skipped) { Write-Host "     - $item" -ForegroundColor Yellow }
}

if ($script:TempRoot -and (Test-Path -LiteralPath $script:TempRoot)) {
    Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($script:Failures.Count -gt 0) {
    Write-Host 'onePress v' -NoNewline
    Write-Host "$version 安装失败（harnesses: $scope）" -ForegroundColor Red
    exit 1
}

Write-Host "onePress v$version 安装完成（harnesses: $scope）" -ForegroundColor Green
exit 0