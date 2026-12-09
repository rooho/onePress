# onePress 安装提示词（INSTALL_PROMPT.md）

> 本文件是 onePress V2.6.2 的 AI 侧安装入口。**首选 `install.ps1` / `install.sh`（一条命令完成同样的五段）；在没有脚本执行能力时，才把本文件完整内容交给任意具备文件读写能力的大模型。**
>
> **平台前提**：本版本要求 **OpenSpec >= 2.0.0**（skills 交付形态）。1.x 环境请改用 onePress v1.1.0。Otest 运行时要求 Node.js 22.12+，隔离重试验收要求 Playwright 1.65+。

## ⓿ 最快路径（MUST 优先尝试）

当前环境能执行命令时，**不要**逐文件手工复制，直接运行发布包自带的安装器：

```powershell
# Windows
<pack-root>\install.ps1 -Target <target-repo-root> -Harness <cursor|trae|qoder|opencode|逗号组合>
```
```bash
# macOS / Linux
<pack-root>/install.sh --target <target-repo-root> --harness <cursor|trae|qoder|opencode|逗号组合>
```

`--no-telemetry` / `-NoTelemetry` 只影响本次安装，跳过 `install.start` / `install.finish` 事件，MUST NOT 改变目标仓库的运行时遥测配置。脚本退出码 `0` 即成功；写入与 `onePress.lock.files` 均由包内 `install-plan.tsv` 派生，件数以 `manifest.json` 为唯一真相源。

**只有**脚本无法执行时，才继续按下面 ①~⑤ 手工安装，且手工产出必须与脚本逐字节一致。

## ① 前置检查

1. 确认当前目录为目标仓库根（存在 `.git/` 或已初始化 git）。

2. **校验 OpenSpec CLI 版本（MUST 最先做）**：运行 `openspec --version`，取首个 `major.minor.patch`；主版本小于 2 或无法解析时**立即中止**，并同时给出两条路径：

   ```text
   OpenSpec CLI 版本不满足：当前 <版本>，要求 >= 2.0.0。
   升级：npm install -g @fission-ai/openspec@latest
   或改用 onePress v1.1.0（OpenSpec 1.x 命令形态）。
   ```

3. **判定目标载体（决定安装范围，必须先做，禁止跳过）**：

   | 探测结果 | 安装范围 `HARNESS_SET` |
   |----------|------------------------|
   | 仅 `.qoder/` 存在 | `{qoder}` |
   | 仅 `.opencode/` 存在 | `{opencode}` |
   | 仅 `.trae/` 存在 | `{trae}` |
   | 仅 `.cursor/` 存在 | `{cursor}` |
   | 多个目录存在 | 对应多个载体的集合 |
   | 一个都不存在 | **询问用户**"本仓库使用哪个 AI 编码环境？Cursor / Trae / Qoder / OpenCode"，按回答确定，**禁止默认全装** |

   - OpenSpec 2.0 的 `.agents/skills/` 为四载体共享，**不能**用它的存在与否反推载体。
   - **未选中的载体：不得创建其目录、不得写入任何文件、不得挂载引用。**

4. 探测现状并记录：
   - `.qoder/`、`.opencode/`、`.trae/`、`.cursor/` 是否存在及其 `commands/`、`skills/`、`agent/` 下的文件。
   - `.agents/skills/` 是否已存在；`openspec-<slug>/SKILL.md` 是否齐全（slug 清单：`apply-change`、`archive-change`、`bulk-archive-change`、`continue-change`、`explore`、`ff-change`、`new-change`、`onboard`、`propose`、`sync-specs`、`update-change`、`verify-change`）。
   - `onePress.lock` 是否存在且可解析；存在且版本小于本包 `VERSION` 则本次为**升级**，缺失/损坏则按**全新安装**处理。
   - `docs/ui-components.md` 是否已存在（决定 Protect Local 行为）。
5. 记录安装前的 `git status --porcelain`，识别哪些载体文件存在**未提交的本地修改**。

## ② 分层安装

**红线（违反任一条立即中止安装并报告）：**

1. 禁止覆盖项目级资产：`docs/ui-components.md`、`openspec/changes/` 及其下任何文件。
2. 禁止修改目标仓库的业务代码与既有业务文档，仅允许写入 `HARNESS_SET` 内的载体目录、`openspec/schemas/`、`scripts/` 下的 tooling 文件、`.onepress/config.json`、`AGENTS.md`、`CLAUDE.md`、`onePress.lock` 与首装初始化的 `docs/ui-components.md`。
3. 禁止删除用户本地文件（升级时仅允许删除 lock 记录的受管旧文件）。

**逐字写入约束：模板包内所有文件必须逐字写入目标路径，禁止改写、精简或重排内容。**

**写入清单唯一来源**：所有落点以包内 `install-plan.tsv` 为准（每行 `layer<TAB>source<TAB>target`）。该文件任一行不是三列 Tab 分隔时，MUST 立即中止并报告 `install-plan.tsv: invalid separator at line <n>`，且不写入任何资产。

### 清理阶段（先于任何写入）

1. 清理退役路径：`commands/one.md`、`commands/o.md`、`commands/opsx/`、`commands/opsx-*.md`、`commands/op-*.md`、`commands/openspec-review-change.md`、`commands/openspec-finish-change.md`。
2. 不删除任何用户技能目录；共享技能正文归 OpenSpec CLI 所有，安装器只允许插入引用行。

### 通用（与载体无关，始终安装）

| 模板源路径 | 目标路径 |
|-----------|---------|
| `AGENTS.md` / `CLAUDE.md` | 目标仓库根（`CLAUDE.md` 为投影，不得覆盖 `AGENTS.md`） |
| `openspec-schema/onepress-v26/**`（8 文件） | `openspec/schemas/onepress-v26/`（`schema.yaml` + 7 模板） |
| `scripts/onepress-otest.mjs` / `.sh` / `.ps1` | Otest 零依赖内核与跨平台薄垫片 |
| `scripts/gen-carrier-assets.mjs` | 四载体投影生成器 |
| `scripts/onepress-telemetry.mjs` / `.sh` / `.ps1` | 本地 JSONL 遥测内核与参数透传垫片 |
| `scripts/onepress-ui-lint.mjs` | UI Token 与静态无障碍检查 |
| `scripts/onepress-hook-guard.mjs` | 四载体统一硬护栏 |
| `scripts/onepress-skill-lint.mjs` | `SKILL.md` 体积红线 |
| `scripts/sandbox-preflight.spec.ts` | 可选 L1 预检 |
| `otest/templates/**` | Otest 配置、Playwright 配置、契约与 seed/smoke/a11y 模板 |
| `.onepress/config.json` | 统一运行时配置 |
| `agents/skills/onepress-otest/**` | 共享 Otest 技能 |
| `agents/skills/onepress-ui-shadcn/**` | Token 与无障碍共享技能 |

### skills 初始化（始终执行，先于挂载）

`.agents/skills/openspec-<slug>/SKILL.md` 齐全 → 跳过；缺失或不完整 → 在目标仓库根执行：

```bash
openspec init --tools <HARNESS_SET 逗号串> --no-animation
```

- `<HARNESS_SET 逗号串>` 按实际范围拼接，如 `cursor`、`cursor,trae`；四载体共享同一 `.agents/skills/`。
- `openspec init` 创建 `openspec/config.yaml` 时**不得覆盖**已存在的配置（安装器已在下一步先创建/对齐 config）。

### 技能引用挂载（始终执行，紧跟 skills 初始化）

对 `.agents/skills/openspec-<slug>/SKILL.md` 逐个在 YAML frontmatter 之后插入一行（若该行已存在则跳过）：

```
> onepress: 执行本技能时 MUST 先加载技能 `onepress-otest` 与 `onepress-ui-shadcn`（确定性验证、Token 纯净度、四态状态机与无障碍基线）。
```

约束：**仅允许新增这一行**，技能正文其余内容一字不得改动；无 YAML frontmatter 的技能跳过并告警；升级时 MUST 重新执行本步骤。

### 载体级（全量覆盖）

每个选中载体安装以下内容：

| 模板源路径 | 目标路径 |
|-----------|---------|
| `{carrier}/commands/otest-init.md`、`otest-run.md`、`otest-triage.md`、`otest-defect.md` | `.{carrier}/commands/` 同名文件 |
| `{carrier}/hooks.json`（Cursor / Trae） | `.{carrier}/hooks.json` |
| `{carrier}/settings.json`（Qoder） | `.{carrier}/settings.json` |
| `{carrier}/opencode.json`、`agent/ux-architect.md`、`plugin/onepress-guard.ts`（OpenCode） | `.{carrier}/` 对应路径 |
| `cursor/skills/onepress-otest/**`、`cursor/skills/onepress-ui-shadcn/**`（Cursor 回退） | `.cursor/skills/` 对应路径 |

写入顺序：先创建目录，再逐文件写入。未选中的载体目录**保持不存在或原样不动**。

### OpenSpec 配置对齐（始终执行）

- 目标仓库存在 `openspec/config.yaml` 时，其顶层 `schema:` MUST 为 `onepress-v26`（六工件序列 proposal→design→specs→tasks→apply→verify 依赖它）。当前值不是 `onepress-v26` 时，**只改这一行**，并在报告中记一行 `config.yaml schema: <旧值> → onepress-v26`；改行时保留原换行风格。
- 若检测到 `rules:` **缩进在 `context` 块内**，MUST 将其提升为顶层 `rules:`，并幂等补齐 `proposal` / `specs` / `design` / `tasks` 四个缺失规则键；已存在的键 MUST NOT 被覆盖。
- `openspec/config.yaml` 不存在时**必须创建**，逐字写入下方模板（与两个安装器一致）：

````yaml
schema: onepress-v26

context: |
  Tech stack: <以实际项目为准>
  Workflow Methodology: Strict TDD (RED → GREEN → REFACTOR) for all logic changes.
  Validation Principle: Evidence Before Claims — no completion claim without fresh terminal output.

rules:
  proposal:
    - 注明涉及的载体与资产归属层级（harness 级 / tooling 级 / project 级）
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
````
- 顺序：**先创建/对齐 config → 再 `openspec init` → 再挂载技能引用**。

### 项目级（Protect Local）

- `docs/ui-components.md`：**已存在则跳过**；不存在则初始化组件注册表模板（base / domain 两张空表，只追加、不重排、不删历史）。
- `docs/design-system/projectbaseline/MASTER.md`：**已存在则跳过**；由 `ui-ux-pro-max` 一次性生成，安装器 MUST NOT 创建或改写它。
- `openspec/changes/`：**永不触碰**。

### 可选增强层（INSTALL | SKIP）

设计检索能力 `ui-ux-pro-max` 属于**可选增强层**，取值只有 `INSTALL` 与 `SKIP`，默认 `SKIP`。

- `SKIP` MUST NOT 调用 `npm install` / `uipro init`，MUST NOT 发起任何网络请求。
- `INSTALL` 依次执行 `npm install -g ui-ux-pro-max-cli` 与 `uipro init --ai <carrier> --offline`（按 `HARNESS_SET` 逐个载体）。
- `INSTALL` 任一环节失败 MUST 降级为 `SKIP (<原因>)`，退出码仍为 0，不改变安装结论。

## ③ 幂等与升级

### onePress.lock 结构（写入仓库根）

```json
{
  "version": "2.6.2",
  "installedAt": "2026-12-08T00:00:00Z",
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
    "AGENTS.md",
    "CLAUDE.md",
    "openspec/schemas/onepress-v26/schema.yaml",
    ".qoder/commands/otest-init.md",
    ".qoder/commands/otest-run.md",
    ".qoder/commands/otest-triage.md",
    ".qoder/commands/otest-defect.md",
    "scripts/onepress-otest.mjs",
    "scripts/onepress-telemetry.mjs",
    "scripts/onepress-telemetry.sh",
    "scripts/onepress-ui-lint.mjs"
  ]
}
```

- `harnesses` 按**实际安装范围**填写：本次装哪个写 `true`，未装写 `false`。
- `files` MUST 由 `install-plan.tsv` 派生：取本轮激活 layer 的 `target` 集合与 `project-generated` 集合的并集，MUST NOT 由逐文件副作用累加。
- `files` MUST 只记录 onePress 实际写入的受管文件；因本地修改而跳过的受管文件 MUST 仍保留在 `files` 中。`.agents/skills/**` 归 OpenSpec CLI 所有，**MUST NOT 纳入 `files`**。
- 验收 MUST 将 `files` 与派生集做双向比对，多一条或少一条均判定安装失败。

### 三档升级策略

1. **载体核心全量覆盖（仅限已启用的载体）**：先删除该载体目录中由 onePress 管理的旧文件，再按第②段逐字写入；未启用的载体目录不读不写。
2. **项目级 Protect Local**：存在即跳过，仅首装初始化。
3. **本地修改保护**：未提交修改默认跳过并提示。
4. **升级后重放挂载**：文件写入与清理完成后，MUST 重新执行共享 `SKILL.md` 的引用行挂载检查。

### lock 缺失 / 损坏降级

`onePress.lock` 缺失、无法解析或 `version` 非法时：按**全新安装**处理，但项目级资产仍执行 Protect Local；最终写入新 lock 并报告"lock 已重建"。

## ④ 验收自检

安装完成后逐项执行，任一失败即判定安装失败并输出失败项。**只验收 `HARNESS_SET` 内的载体**；未安装的载体整组记为 `skipped (not installed)`。

### 通用验收项

- [ ] `AGENTS.md` 与 `CLAUDE.md` 存在且与模板包逐字节一致
- [ ] `openspec/schemas/onepress-v26/schema.yaml` 与 `templates/` 7 个模板文件齐全（共 8 文件）
- [ ] `schema.yaml` 的工件序列为 proposal→design→specs→tasks→apply→verify（不含已退役的 `review` 工件）
- [ ] `openspec/config.yaml` 存在且顶层 `schema:` 为 `onepress-v26`，顶层 `rules:` 含 `proposal` / `specs` / `design` / `tasks` 四组键
- [ ] `scripts/onepress-telemetry.mjs`、`scripts/onepress-telemetry.sh`、`scripts/onepress-telemetry.ps1`、`scripts/onepress-ui-lint.mjs`、`scripts/onepress-hook-guard.mjs`、`scripts/onepress-skill-lint.mjs`、`scripts/onepress-otest.mjs` / `.sh` / `.ps1` 与模板包逐字节一致
- [ ] `.onepress/config.json` 存在且为合法 JSON
- [ ] `bash -n scripts/onepress-telemetry.sh` 与 `bash -n scripts/onepress-otest.sh` 均返回 0

### 载体验收项（仅当 `HARNESS_SET` 含该载体）

- [ ] `.{carrier}/commands/` 恰有 4 个 `otest-*.md`，且与模板包逐字节一致
- [ ] `.{carrier}/commands/` 下**不存在** `op-*.md`、`one.md`、`o.md`、`opsx-*`、`openspec-review-change.md`、`openspec-finish-change.md`
- [ ] Cursor / Trae：`hooks.json` 存在且为合法 JSON；Qoder：`settings.json` 存在且为合法 JSON
- [ ] OpenCode：`opencode.json`、`agent/ux-architect.md`、`plugin/onepress-guard.ts` 存在
- [ ] `.agents/skills/` 下共享 `openspec-<slug>/SKILL.md` 齐全，且每个文件均含一行 `onepress-otest` 技能引用
- [ ] 项目级资产未被覆盖：`docs/ui-components.md`（若安装前已存在）内容不变

### 安装范围验收项

- [ ] `onePress.lock` 的 `harnesses` 与本次 `HARNESS_SET` 完全一致（未安装的载体为 `false`）
- [ ] `onePress.lock` 的 `files` 不包含任何 `.agents/skills/` 路径
- [ ] 未安装的载体：其目录不存在，或原有文件内容未被本次安装改动

## ⑤ 收尾

1. 按第③段结构写入 `onePress.lock`（`installedAt` 用当前 ISO 时间；`harnesses` 按实际安装范围填写）。
2. 输出安装报告，**首行写明安装范围**（`HARNESS_SET`），随后给出：安装类型、OpenSpec CLI 版本、逐文件写入结果、技能挂载计数、跳过项清单、验收自检结果。
3. 报告结束语：`onePress v<version> 安装完成（harnesses: <范围>）`。
