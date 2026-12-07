# onePress 安装提示词（INSTALL_PROMPT.md）

> 本文件是 onePress 的 AI 侧安装入口。**首选 `install.ps1` / `install.sh`（一条命令完成同样的五段）；在没有脚本执行能力时，才把本文件完整内容交给任意具备文件读写能力的大模型**，它会按以下五段执行安装。**执行者只需通用文件读写能力，无需 Node.js、Python 或任何运行时。**
>
> **平台前提**：本版本要求 **OpenSpec >= 2.0.0**（skills 交付形态）。1.x 环境请改用 onePress v1.1.0。Otest 运行时要求 Node.js 22+，隔离重试验收要求 Playwright 1.65+。

## ⓿ 最快路径（MUST 优先尝试）

当前环境能执行命令时，**不要**逐文件手工复制，直接运行模板包自带的安装器：

```powershell
# Windows
<pack-root>\install.ps1 -Target <target-repo-root> -Harness <qoder|opencode|trae|cursor|both|all|逗号组合> [-UiUxProMax <install|skip>]
```
```bash
# macOS / Linux
<pack-root>/install.sh --target <target-repo-root> --harness <qoder|opencode|trae|cursor|both|all|逗号组合> [--ui-ux-pro-max <install|skip>]
```

可选参数 `--ui-ux-pro-max` / `-UiUxProMax` 只接受 `install | skip`，默认 `skip`；`skip` MUST NOT 发起网络请求，`install` 失败降级为 `SKIP (<原因>)` 且不改变安装结论。`--no-telemetry` / `-NoTelemetry` 只影响本次安装，跳过 `install.start` / `install.finish` 事件，MUST NOT 改变目标仓库的运行时遥测配置。

它会在数秒内完成 ①~⑤ 的全部工作（探测 / 清理 / 写入 / config 对齐 / skills 初始化 / 挂载 / lock / 自检），退出码 `0` 即成功。写入与 `onePress.lock.files` 均由包内 `install-plan.tsv` 派生，件数以 `manifest.json` 为唯一真相源。把它的报告原样转述给用户即可，不要重复校验。

**只有**脚本无法执行（无 shell、无执行权限、环境禁止运行命令）时，才继续按下面 ①~⑤ 手工安装，且手工产出必须与脚本逐字节一致。

## ① 前置检查

1. 确认当前目录为目标仓库根（存在 `.git/` 或已初始化 git）。

2. **校验 OpenSpec CLI 版本（MUST 最先做）**：运行 `openspec --version`，取首个 `major.minor.patch`；主版本小于 2 或无法解析时**立即中止**，并同时给出两条路径：

   ```text
   OpenSpec CLI 版本不满足：当前 <版本>，要求 >= 2.0.0。
   升级：npm install -g @fission-ai/openspec@latest
   或改用 onePress v1.1.0（OpenSpec 1.x 命令形态）。
   ```

3. **判定目标 harness（决定安装范围，必须先做，禁止跳过）**：

   | 探测结果 | 安装范围 `HARNESS_SET` |
   |----------|------------------------|
   | 仅 `.qoder/` 存在 | `{qoder}` |
   | 仅 `.opencode/` 存在 | `{opencode}` |
   | 仅 `.trae/` 存在 | `{trae}` |
   | 仅 `.cursor/` 存在 | `{cursor}` |
   | 多个目录存在 | 对应多个 harness 的集合 |
   | 一个都不存在 | **询问用户**"本仓库使用哪个 AI 编码环境？Qoder / OpenCode / Trae / Cursor / 全部"，按回答确定，**禁止默认全装** |

   - **注意**：OpenSpec 2.0 的 `.agents/skills/` 为四 harness 共享，**不能**用它的存在与否反推 harness；`openspec init --tools qoder` 也不会创建 `.qoder/` 目录。
   - **自身环境佐证**：你在 Qoder 中运行 → 倾向 Qoder；在 OpenCode 中运行 → 倾向 OpenCode；在 Trae 中运行 → 倾向 Trae；在 Cursor 中运行 → 倾向 Cursor。佐证与目录探测冲突时，以用户确认为准。
   - 判定结论 MUST 在报告首行写明，后续 ②③④ 全部以 `HARNESS_SET` 为准。
   - **未选中的 harness：不得创建其目录、不得写入任何文件、不得挂载引用。**

4. 探测现状并记录：
   - `.qoder/`、`.opencode/`、`.trae/`、`.cursor/` 是否存在及其 `commands/`、`skills/`、`agent/` 下的文件。
   - `.agents/skills/` 是否已存在；`openspec-<slug>/SKILL.md` 12 个是否齐全（slug 清单：`apply-change`、`archive-change`、`bulk-archive-change`、`continue-change`、`explore`、`ff-change`、`new-change`、`onboard`、`propose`、`sync-specs`、`update-change`、`verify-change`）。
   - `onePress.lock` 是否存在且可解析（JSON）；存在且版本小于本包 `VERSION` 则本次为**升级**，缺失/损坏则按**全新安装**处理。
   - `docs/ui-components.md` 是否已存在（决定 Protect Local 行为）。
5. 记录安装前的 `git status --porcelain`，识别哪些 harness 文件存在**未提交的本地修改**。

## ② 分层安装

**红线（违反任一条立即中止安装并报告）：**

1. 禁止覆盖项目级资产：`docs/ui-components.md`、`openspec/changes/` 及其下任何文件。
2. 禁止修改目标仓库的业务代码与既有业务文档（仅允许写入 `HARNESS_SET` 内的 `.qoder/`、`.opencode/`、`.trae/`、`.cursor/`、`openspec/schemas/`、`scripts/onepress-gate.sh`、`scripts/onepress-plan-lint.sh`、`scripts/onepress-design-lint.sh`、`scripts/onepress-evidence-lint.sh`、`scripts/onepress-review-lint.sh`、`scripts/onepress-verify.sh`、`scripts/onepress-telemetry.sh`、`scripts/onepress-telemetry.ps1`、`scripts/sandbox-preflight.spec.ts`、`onePress.lock`、`docs/ui-components.md`（首装初始化）、`.agents/skills/`（**仅允许插入技能引用行，禁止改写技能正文**））。
3. 禁止删除用户本地文件（升级时仅允许删除将被全量覆盖的 harness 目录内的旧文件、退役入口与 OpenSpec 1.x 生成物）。

**逐字写入约束：模板包内所有文件必须逐字写入目标路径，禁止改写、精简或重排内容；无法逐字写入时中止并报告。**

**写入清单唯一来源**：所有落点以包内 `install-plan.tsv` 为准（每行 `layer<TAB>source<TAB>target`）。该文件任一行不是三列 Tab 分隔时，MUST 立即中止并报告 `install-plan.tsv: invalid separator at line <n>`，且不写入任何资产。

### 清理阶段（先于任何写入）

1. 运行包内 `scripts/onepress-skills-prune.sh`（Windows 用同名 `.ps1`），透传 `--root <target>`、`--version <VERSION>`、`--harness <HARNESS_SET>`，`--dry-run` 时透传 `--dry-run`。
2. 清理旧版 onePress 技能目录（版本标记低于本包）与退役路径：`commands/one.md`、`commands/o.md`、`commands/opsx/`、`commands/opsx-*.md`。退役路径被删除时 MUST 输出 `removed retired path: <path>`。
3. 无 `metadata.onepress-version` 标记的用户技能 MUST 保留并告警，不删除。

### 通用（与 IDE 无关，始终安装）

| 模板源路径 | 目标路径 |
|-----------|---------|
| `openspec-schema/onepress-v26/**`（16 文件） | `openspec/schemas/onepress-v26/`（schema.yaml + templates/ 15 文件，含 `ui-spec.md`、`review.md`、`review-ledger.md`、`review-rubric.md`、`verification.md` 与 `code-reviewer.md`） |
| `scripts/onepress-gate.sh` | `scripts/onepress-gate.sh`（tooling 层，UI 门禁 0.5） |
| `scripts/onepress-plan-lint.sh` | `scripts/onepress-plan-lint.sh`（tooling 层，plan + design + tasks 结构门禁） |
| `scripts/onepress-design-lint.sh` | `scripts/onepress-design-lint.sh`（tooling 层，design.md §0–§6 契约与 D-01～D-10 检查） |
| `scripts/onepress-evidence-lint.sh` | `scripts/onepress-evidence-lint.sh`（tooling 层，verification-evidence 证据门禁） |
| `scripts/onepress-review-lint.sh` | `scripts/onepress-review-lint.sh`（tooling 层，review.md 回执与哈希门禁） |
| `scripts/onepress-verify.sh` | `scripts/onepress-verify.sh`（tooling 层，证据编排与 `--range`/`--churn`） |
| `<qoder|trae|cursor|opencode>/commands/op-<key>.md`（14 个） | 所选 harness 的 `commands/op-<key>.md`（用户入口 `/op-<key>`；键集合固定为 propose / explore / new / continue / ff / update / apply / verify / finish / sync / archive / bulk-archive / onboard / review；每个文件只转发一个目标） |
| `scripts/sandbox-preflight.spec.ts` | `scripts/sandbox-preflight.spec.ts`（tooling 层，L1 可选） |
| `scripts/onepress-otest.mjs` / `.sh` / `.ps1` | Otest 零依赖内核与跨平台薄垫片 |
| `scripts/gen-carrier-assets.mjs` | 从 8 份 SSOT 生成四载体命令与 Cursor 回退技能 |
| `otest/templates/**` | Otest 配置、Playwright 配置、Zod 契约与 seed/smoke/a11y 模板 |
| `agents/skills/onepress-otest/**` | 共享 Otest 技能（1 份 SKILL.md + 3 份 references） |
| `{qoder,opencode,trae,cursor}/commands/otest-*.md` | 四载体各 4 个薄命令投影 |

### skills 初始化（始终执行，先于挂载）

`.agents/skills/openspec-<slug>/SKILL.md` 12 个齐全 → 跳过；缺失或不完整 → 在目标仓库根执行：

```bash
openspec init --tools <HARNESS_SET 逗号串> --no-animation
```

- `<HARNESS_SET 逗号串>` 按实际范围拼接，如 `qoder`、`qoder,opencode`；四 harness 共享同一 `.agents/skills/`。
- `openspec init` 创建 `openspec/config.yaml` 时**不得覆盖**已存在的配置（安装器已在下一步先创建/对齐 config）。
- skills 不完整且无 openspec CLI 时：报告中明确写"技能存在但无挂载点"，不得当作安装成功。

### 技能引用挂载（始终执行，紧跟 skills 初始化）

对 `.agents/skills/openspec-<slug>/SKILL.md`（12 个）逐个在 YAML frontmatter 之后插入一行（若该行已存在则跳过）：

```
> onepress: 执行本技能时 MUST 先加载技能 `onepress-discipline`（Token 纯净度、四态状态机、无障碍基线、破坏性操作防呆铁律）。
```

约束：**仅允许新增这一行**，技能正文其余内容一字不得改动；无 YAML frontmatter 的技能跳过并告警；升级时 MUST 重新执行本步骤（`openspec update` 会覆盖 `.agents/skills`，引用行可能丢失）。

### Harness 级（全量覆盖）

**仅 OpenCode（`HARNESS_SET` 含 `opencode` 时）**

| 模板源路径 | 目标路径 |
|-----------|---------|
| `opencode/opencode.json` | `.opencode/opencode.json` |
| `opencode/agent/ux-architect.md` | `.opencode/agent/ux-architect.md` |
| `opencode/commands/openspec-review-change.md` | `.opencode/commands/openspec-review-change.md` |
| `opencode/commands/openspec-finish-change.md` | `.opencode/commands/openspec-finish-change.md` |
| `opencode/skills/superpowers-tdd/SKILL.md` | `.opencode/skills/superpowers-tdd/SKILL.md` |

**仅 Qoder（`HARNESS_SET` 含 `qoder` 时）**

| 模板源路径 | 目标路径 |
|-----------|---------|
| `qoder/skills/onepress-discipline/SKILL.md` | `.qoder/skills/onepress-discipline/SKILL.md` |
| `qoder/commands/openspec-review-change.md` | `.qoder/commands/openspec-review-change.md` |
| `qoder/commands/openspec-finish-change.md` | `.qoder/commands/openspec-finish-change.md` |

**仅 Trae（`HARNESS_SET` 含 `trae` 时）**

| 模板源路径 | 目标路径 |
|-----------|---------|
| `trae/skills/onepress-discipline/SKILL.md` | `.trae/skills/onepress-discipline/SKILL.md` |
| `trae/commands/openspec-review-change.md` | `.trae/commands/openspec-review-change.md` |
| `trae/commands/openspec-finish-change.md` | `.trae/commands/openspec-finish-change.md` |

**仅 Cursor（`HARNESS_SET` 含 `cursor` 时）**

| 模板源路径 | 目标路径 |
|-----------|---------|
| `cursor/skills/onepress-discipline/SKILL.md` | `.cursor/skills/onepress-discipline/SKILL.md` |
| `cursor/commands/openspec-review-change.md` | `.cursor/commands/openspec-review-change.md` |
| `cursor/commands/openspec-finish-change.md` | `.cursor/commands/openspec-finish-change.md` |

写入顺序：先创建目录，再逐文件写入。未选中的 harness 目录**保持不存在或原样不动**。

### OpenSpec 1.x 命令清理（仅升级时命中）

按 `HARNESS_SET` 清理旧命令（存在未提交修改的跳过并记录）：

- Qoder：`.qoder/commands/opsx/*.md`（整个 `opsx/` 目录删除），onePress 托管命令改为 `.qoder/commands/openspec-review-change.md`。
- OpenCode / Trae / Cursor：`commands/opsx-new.md`、`opsx-apply.md`、`opsx-verify.md`、`opsx-review.md`（旧评审命令，必须删除以避开双入口）。
- 四端：`commands/one.md` 与 `commands/o.md` MUST 被删除，且 MUST NOT 再被写入。

清理后不得重建任何 `/opsx:*` 工作流命令；工作流一律由 `.agents/skills/openspec-*` 承载。

### OpenSpec 配置对齐（始终执行）

- 目标仓库存在 `openspec/config.yaml` 时，其顶层 `schema:` MUST 为 `onepress-v26`（十一工件序列 brainstorm→…→plan→review→apply→verify-report→verify→finalize 依赖它）。当前值不是 `onepress-v26` 时，**只改这一行**，并在报告中记一行 `config.yaml schema: <旧值> → onepress-v26`；**改行时保留原换行风格**：CRLF 文件的该行末尾有 `\r`，不要一并删掉。
- 若检测到 `rules:` **缩进在 `context` 块内**（2.0.0 旧结构），MUST 将其提升为顶层 `rules:`（保留 `rules:` 前后的 `context` 文本与换行风格），并在报告中记一行 `config.yaml rules: nested(context) → top-level`；**`rules` MUST NOT 留在 `context` 块内**，否则 OpenSpec 只把它当普通上下文，规则不会按工件注入。迁移后 MUST 幂等补齐 `proposal` / `plan` / `apply` / `verify-report` 四个缺失规则键；已存在的键 MUST NOT 被覆盖，重复执行 MUST NOT 改变文件内容。
- `openspec/config.yaml` 不存在时**必须创建**，逐字写入下方模板（与 `install.sh` / `install.ps1` 的 `OpenSpecConfigTemplate` 完全一致）：

````yaml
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
    - design 阶段写完后 MUST 运行 scripts/onepress-design-lint.sh --change <change-dir> 并修复所有 Tier A FAIL
  apply:
    - TDD 铁律：没有先失败的测试，绝不编写生产代码
    - 根因调试铁律：连续两次修复无效必须停止补丁并按四阶段溯源
    - 每个任务完成后 MUST 在 apply.md 粘贴真实命令输出与退出码
    - review 工件 MUST 已生成（Result: PASS/SKIP），并运行 scripts/onepress-review-lint.sh 且退出 0
  verify-report:
    - 必须在终端重新运行测试/构建/lint/UI 门禁，禁止复用历史结果
    - 必须执行一次冷上下文代码盲审，Critical 与 Important 必须为 0
    - 必须运行 scripts/onepress-evidence-lint.sh 并修复所有 FAIL
````
- 顺序：**先创建/对齐 config → 再 `openspec init` → 再挂载技能引用**。`openspec init` 在 `config.yaml` 已存在时不会覆盖。

### 文档与发布仓边界（不安装）

- `install.ps1`、`install.sh` 属 installer 层，是首选安装入口（一条命令完成探测 / 写入 / 自检 / 报告）；本文件是它的等价 AI 兜底，两者产出必须逐字节一致。
- `ASSETS.md`、`README-ch.md`、`README.md` 属 `docs` 层，**不写入目标仓库**。
- `openspec/`（自托管规范工作区）与 `blueprint/`（迭代纲领）属开发仓，**不在发布包内**；发布包由开发仓的 `pack/` 目录生成。要注入目标仓库的 schema 取自本包内的 `openspec-schema/`。

### 项目级（Protect Local）

- `docs/ui-components.md`：**已存在则跳过**（输出 `skipped (exists)`）；不存在则以下列逐字模板初始化。若已存在但表头不含「适用骨架」，输出一条迁移 `WARN` 并附目标表头，**不得改写文件**。

````markdown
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
````
- `docs/design-system/projectbaseline/MASTER.md`：**已存在则跳过**（输出 `skipped (exists)`）；本文件由 `ui-ux-pro-max` 在项目初始化时一次性生成，安装器 MUST NOT 创建或改写它。
- `openspec/changes/`：**永不触碰**。

### 本地未提交修改保护

写入任一 harness 级文件前，若该文件在 `git status --porcelain` 中命中未提交修改，则**提示用户并跳过该文件**，继续安装其余文件；所有此类跳过项 MUST 在最终报告中列出。

### 可选增强层（INSTALL | SKIP）

设计检索能力 `ui-ux-pro-max` 属于**可选增强层**，取值只有 `INSTALL` 与 `SKIP`，默认 `SKIP`。

- `SKIP` MUST NOT 调用 `npm install` / `uipro init`，MUST NOT 发起任何网络请求。
- `INSTALL` 依次执行 `npm install -g ui-ux-pro-max-cli` 与 `uipro init --ai <harness> --offline`（按 `HARNESS_SET` 逐个 harness，在目标仓库根执行）。
- `INSTALL` 任一环节失败 MUST 降级为 `SKIP (<原因>)`（如 `SKIP (npm install failed)`、`SKIP (uipro init failed: qoder)`），退出码仍为 0，不改变安装结论。
- 报告第⑤段输出**且仅输出一行**结论：`ui-ux-pro-max：INSTALL` 或 `ui-ux-pro-max：SKIP` / `ui-ux-pro-max：SKIP (<原因>)`。
- `SKIP` MUST NOT 视为安装失败，MUST NOT 重试、MUST NOT 因此向用户索要额外权限。

## ③ 幂等与升级

### onePress.lock 结构（写入仓库根）

```json
{
  "version": "2.6.0",
  "installedAt": "2026-11-16T00:00:00Z",
  "harnesses": {
    "qoder": true,
    "opencode": false,
    "trae": false,
    "cursor": false
  },
  "protectedAssets": [
    "docs/ui-components.md",
    "openspec/changes/"
  ],
  "files": [
    "openspec/schemas/onepress-v26/schema.yaml",
    ".qoder/skills/onepress-discipline/SKILL.md",
    ".qoder/commands/op-apply.md",
    ".qoder/commands/openspec-review-change.md",
    ".qoder/commands/openspec-finish-change.md",
    "scripts/onepress-gate.sh",
    "scripts/onepress-plan-lint.sh",
    "scripts/onepress-design-lint.sh"
  ]
}
```

- `harnesses` 按**实际安装范围**填写：本次装哪个写 `true`，未装写 `false`。
- `files` MUST 由 `install-plan.tsv` 派生：取本轮激活 layer 的 `target` 集合与 `project-generated` 集合的并集，MUST NOT 由逐文件副作用累加。
- `files` MUST 只记录 onePress 实际写入的受管文件（纯路径，无中文后缀）；因本地修改而跳过的受管文件 MUST 仍保留在 `files` 中（报告单列 `skipped but owned`）。`.agents/skills/**` 归 OpenSpec CLI 所有，**MUST NOT 纳入 `files`**。
- 验收 MUST 将 `files` 与派生集做双向比对，多一条或少一条均判定安装失败。

### 安装范围与增量

- 本次 `HARNESS_SET` 之外的 harness，其 `harnesses` 值保持原状（首次为 `false`），**不得因为对方目录存在就顺手安装**。
- 若某 harness 在 lock 中为 `false`、而本次探测到它确有目录且用户确认要装，则视为**该 harness 的首次安装**：只写它的文件并把它置 `true`，不动另一个已装的 harness。
- 升级时**仅全量覆盖 lock 中为 `true` 的 harness**；为 `false` 的 harness 目录不读、不写、不删。

### 三档升级策略

1. **Harness 核心全量覆盖（仅限已启用的 harness）**：升级时先删除**该 harness** 目录中由 onePress 管理的旧文件，再按第②段逐字写入，杜绝旧版本残留；未启用的 harness 目录不读不写。删除范围：
   - OpenCode：`commands/`（`openspec-review-change.md`、`openspec-finish-change.md` 除外）、`skills/`、`opencode.json`
   - Trae：`skills/onepress-discipline/`、lock 中记录的命令文件，以及旧版随包直出的 `commands/opsx-new.md`、`opsx-apply.md`、`opsx-verify.md`（**lock 未记录也要删**）
   - Cursor：`skills/onepress-discipline/`、`commands/openspec-review-change.md`、`commands/openspec-finish-change.md`
   - Qoder：`skills/onepress-discipline/`、`.qoder/commands/openspec-review-change.md`、`.qoder/commands/openspec-finish-change.md`；`.qoder/commands/opsx/` 整目录删除
   - 通用：`openspec/schemas/onepress-v26/`
   - **`.agents/skills/`：只允许插入引用行，禁止删除或改写技能正文。**
2. **项目级 Protect Local**：存在即跳过，仅首装初始化。
3. **本地修改保护**：未提交修改默认跳过并提示。
4. **升级后重放挂载**：文件写入与清理完成后，MUST 重新执行 12 个 `SKILL.md` 的引用行挂载检查。

### lock 缺失 / 损坏降级

`onePress.lock` 缺失、无法解析或 `version` 非法时：按**全新安装**处理，但项目级资产仍执行 Protect Local；最终写入新 lock 并报告"lock 已重建"。

## ④ 验收自检

安装完成后逐项执行，任一失败即判定安装失败并输出失败项。
**只验收 `HARNESS_SET` 内的 harness**；未安装的 harness 整组记为 `skipped (not installed)`，不计入失败。

### .opencode 验收项（仅当 `HARNESS_SET` 含 `opencode`）

- [ ] `.opencode/opencode.json` 存在且为合法 JSON
- [ ] `.opencode/commands/openspec-review-change.md` 存在且与模板包逐字节一致
- [ ] `.opencode/commands/openspec-finish-change.md` 存在且与模板包逐字节一致
- [ ] `.opencode/commands/` 下**不存在** `opsx-new.md`、`opsx-apply.md`、`opsx-verify.md`
- [ ] `.opencode/agent/ux-architect.md` frontmatter 含 `mode` 字段
- [ ] `.opencode/skills/superpowers-tdd/SKILL.md` frontmatter `name: superpowers-tdd` 与目录名一致，`description` 长度 1–1024 字符
- [ ] `.opencode/skills/superpowers-tdd/SKILL.md` 包含 `RED`、`GREEN`、`REFACTOR`、`verification-evidence`、`Root-Cause`、`Critical` 六个 V2.2 关键词
- [ ] `.opencode/skills/superpowers-tdd/SKILL.md` 内容与模板包逐字一致

### .qoder / .cursor 验收项（仅当 `HARNESS_SET` 含 `qoder` 或 `cursor`）

- [ ] 对应目录（`.qoder/` 或 `.cursor/`）下 `skills/onepress-discipline/SKILL.md` 存在
- [ ] 该 SKILL.md 包含十三条铁律标题（ui-spec 契约先行 / 需求分流 / 设计检索与降级 / 高保真沙箱与两阶段 / 八项门禁 / Token 纯净度 / 四态状态机 / 无障碍基线 / 防呆与反馈闭环 / 编码前三级评审 / TDD 与根因调试 / 验证双锁 / 任务与设计契约）
- [ ] 该 SKILL.md 包含 `ui-spec.md`、`sandbox-preview`、`ui_change`、`44×44`、`prefers-reduced-motion`、`Review-Status`、`review.md`、`RED`、`GREEN`、`REFACTOR`、`verification-evidence`、`Root-Cause`、`Critical` 十三个关键词
- [ ] 该 SKILL.md 内容与模板包逐字一致
- [ ] 对应目录下 `commands` 中存在 onePress 托管 review 命令与组合收尾命令（Qoder：`commands/openspec-review-change.md`、`commands/openspec-finish-change.md`；Cursor 同名），与模板包逐字节一致，且 frontmatter `description` 以 `[internal]` 开头
- [ ] `.agents/skills/` 下 12 个 `openspec-<slug>/SKILL.md` 全部存在，且每个文件均含一行 `onepress-discipline` 技能引用
- [ ] Qoder：`.qoder/commands/opsx/` 目录不存在；`.qoder/commands/openspec-review-change.md` 与 `.qoder/commands/openspec-finish-change.md` 均存在
- [ ] 所选 harness 的 `commands/` 恰有 14 个 `op-<key>.md`（键集合：propose / explore / new / continue / ff / update / apply / verify / finish / sync / archive / bulk-archive / onboard / review），每个文件只转发一个目标，且与模板包逐字节一致
- [ ] 四端同名 `op-<key>.md` 逐字节一致；`commands/one.md` 与 `commands/o.md` 均不存在
- [ ] 项目级资产未被覆盖：`docs/ui-components.md`（若安装前已存在）内容不变

### .trae 验收项（仅当 `HARNESS_SET` 含 `trae`）

- [ ] `.trae/skills/onepress-discipline/SKILL.md` 存在，包含十三条铁律与 `ui-spec.md` / `sandbox-preview` / `ui_change` / `44×44` / `prefers-reduced-motion` / `Review-Status` / `review.md` / `RED` / `GREEN` / `REFACTOR` / `verification-evidence` / `Root-Cause` / `Critical` 关键词，且与模板包逐字一致
- [ ] `.trae/commands/openspec-review-change.md` 与 `.trae/commands/openspec-finish-change.md` 存在且与模板包逐字节一致，`description` 以 `[internal]` 开头
- [ ] `.trae/commands/` 下恰有 14 个 `op-*.md`，且不存在 `one.md`、`o.md`
- [ ] `.trae/commands/` 下不存在 `opsx-new.md`、`opsx-apply.md`、`opsx-verify.md`
- [ ] `.agents/skills/` 下 12 个技能均含一行 `onepress-discipline` 技能引用
- [ ] 项目级资产未被覆盖：`docs/ui-components.md`（若安装前已存在）内容不变

### 共享 skills 挂载验收（任一 harness 安装即执行）

- [ ] `.agents/skills/openspec-{apply-change,archive-change,bulk-archive-change,continue-change,explore,ff-change,new-change,onboard,propose,sync-specs,update-change,verify-change}/SKILL.md` 共 12 个文件存在
- [ ] 每个 `SKILL.md` 均含 `onepress-discipline` 引用行
- [ ] 引用行位于 frontmatter 之后，除该行外技能正文未被改写

### OpenSpec Schema 验收项

- [ ] `openspec/schemas/onepress-v26/schema.yaml` 与 `templates/` 15 个模板文件齐全（共 16 文件，含 `ui-spec.md`、`review.md`、`review-ledger.md`、`review-rubric.md`、`verification.md` 与 `code-reviewer.md`）
- [ ] `scripts/onepress-telemetry.sh status` 可执行：默认输出 `telemetry: enabled`，`GITHUB_ACTIONS=true` 下输出 `telemetry: disabled (ci)`；`CI=true` 且存在 `AI_AGENT` 时仍为 enabled（surface=agent）；M1 不安装任何 hooks
- [ ] `schema.yaml` 含 `verify-report` 工件（生成 `verification-evidence.md`），且 `verify` 依赖 `verify-report`；含 `review` 工件（生成 `review.md`），且 `apply.requires` 包含 `review`
- [ ] `openspec schemas` 可列出 `onepress-v26 (project)`
- [ ] `openspec/config.yaml` 存在且顶层 `schema:` 为 `onepress-v26`，顶层 `rules:` 含 `proposal` / `specs` / `design` / `tasks` / `plan` / `apply` / `verify-report` 七组键（缺失任一项即判定失败）
- [ ] `openspec/schemas/onepress-v26/schema.yaml` 中每一处 `superpowers:<skill>` 引用都配有 `FALLBACK` 兜底说明（brainstorm / plan / apply / finalize 四处齐全），缺一处即判定失败
- [ ] `openspec/schemas/onepress-v26/templates/plan.md` 含 `**Spec:**`、`## Global Constraints`、`## Review Focus`、`## Evidence Map`、`## File Structure`、`**Files:**`、`**Interfaces:**`、`## Self-Review` 八段结构，缺一段即判定失败
- [ ] `schema.yaml` 的 plan 指令引用 `scripts/onepress-plan-lint.sh`，verify-report 指令引用 `scripts/onepress-evidence-lint.sh`，review 指令引用 `scripts/onepress-review-lint.sh`，且含 `Execution: OpenSpec apply` 适配说明
- [ ] `schema.yaml` 不含任何 `/opsx:` 引用；评审命令入口统一为 `/openspec-review-change`

### 可选增强层验收项

- [ ] 报告含**且仅含一行** `ui-ux-pro-max：INSTALL` 或 `ui-ux-pro-max：SKIP` / `ui-ux-pro-max：SKIP (<原因>)`
- [ ] 默认 `SKIP` 时未执行任何 `npm install` / `uipro init` / 网络请求
- [ ] `INSTALL` 失败已降级为 `SKIP (<原因>)`，安装结论仍为成功（不计入失败项）
- [ ] `docs/design-system/projectbaseline/MASTER.md` 若已存在，内容逐字节不变
- [ ] `scripts/onepress-gate.sh`、`scripts/onepress-plan-lint.sh`、`scripts/onepress-design-lint.sh`、`scripts/onepress-evidence-lint.sh`、`scripts/onepress-review-lint.sh`、`scripts/onepress-verify.sh` 与 `scripts/sandbox-preflight.spec.ts` 存在且与模板包逐字节一致（tooling 层）
- [ ] `bash -n scripts/onepress-plan-lint.sh`、`bash -n scripts/onepress-design-lint.sh`、`bash -n scripts/onepress-evidence-lint.sh`、`bash -n scripts/onepress-review-lint.sh` 与 `bash -n scripts/onepress-verify.sh` 均返回 0
- [ ] L1 预检依赖缺失时报告记 `SKIP`，且安装结论仍为成功（不计入失败项）

### 安装范围验收项

- [ ] `onePress.lock` 的 `harnesses` 与本次 `HARNESS_SET` 完全一致（未安装的 harness 为 `false`）
- [ ] `onePress.lock` 的 `files` 不包含任何 `.agents/skills/` 路径
- [ ] 未安装的 harness：其目录不存在，或原有文件内容未被本次安装改动

### 模板包结构验收项

- [ ] 模板包根条目均在白名单内：`VERSION`、`ASSETS.md`、`INSTALL_PROMPT.md`、`install.ps1`、`install.sh`、`install-plan.tsv`、`manifest.json`、`README-ch.md`、`README.md`、`opencode/`、`qoder/`、`trae/`、`cursor/`、`openspec-schema/`、`scripts/`；出现白名单外条目即判定失败并输出违规路径
- [ ] `opencode/commands/` 恰含 14 个 `op-*.md` 与 `openspec-review-change.md`、`openspec-finish-change.md`，不含 `one.md`、`o.md`

## ⑤ 收尾

1. 按第③段结构写入 `onePress.lock`（`installedAt` 用当前 ISO 时间；`harnesses` 按实际安装范围填写）。
2. 输出安装报告，**首行写明安装范围**（`HARNESS_SET`，例如 `harnesses: qoder`），随后给出：安装类型（全新/升级/单 harness 增量/lock 重建）、OpenSpec CLI 版本、逐文件写入结果、技能挂载计数（mounted / skipped）、跳过项清单（本地修改 / 已存在 / 未安装 harness）、验收自检结果。
3. 报告结束语：`onePress v<version> 安装完成（harnesses: <范围>）`。
