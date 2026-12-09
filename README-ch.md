# onePress

> OpenSpec × Superpowers × Tailwind/shadcn 的桥接方案包——用一段提示词把**整套前端工程流程**装进任意仓库。

onePress V2.6.1 面向"没有专职设计师、由程序员主导"的团队，交付四件事：

1. **规范驱动的工作流**：OpenSpec 2.x 负责*做什么、何时做*，Superpowers 负责*怎么把代码写对*，onePress 负责*长什么样与质量底线*。
2. **确定性质量链**：四个 Otest 入口（`/otest-init`、`/otest-run`、`/otest-triage`、`/otest-defect`）由零依赖 Node 22+ 内核驱动，并配套 `onepress-ui-shadcn` 的 Token 与无障碍基线。
3. **四载体同源投影**：技能与命令只有一份事实源，投影到 Cursor、Trae、Qoder、OpenCode。
4. **纯本地遥测**：JSONL 事件写入 `~/.onepress/telemetry/`，零网络外联，隐私优先可关闭。2.6.1 起 `report --format json` 只输出 live 事件：`sources`、`m2_metrics`、`replay_baseline` 与 `--live-only` 已移除，不再读取历史 replay。

安装零运行时依赖，任意具备文件读写能力的模型都能执行。

---

## 前置要求

| 项 | 要求 |
|----|------|
| 目标仓库 | 已初始化 git |
| OpenSpec CLI | `npm install -g @fission-ai/openspec@latest`（**>= 2.0.0**；1.x 环境请改用 onePress v1.1.0） |
| AI 助手 | Cursor / Trae / Qoder / OpenCode |
| Otest 运行时 | Node.js 22.12+；隔离重试验收要求 Playwright 1.65+ |

---

## 一、安装

把发布包 clone 下来，在**目标仓库根目录**执行对应脚本：

```powershell
# Windows（PowerShell 5.1+）
.\install.ps1
```
```bash
# macOS / Linux
./install.sh
```

常用参数（两侧等价）：

```powershell
.\install.ps1 -Harness qoder     # 只装 Qoder（默认 auto：按 .qoder/ .opencode/ .trae/ .cursor/ 探测）
.\install.ps1 -Harness trae,cursor  # 只装 Trae + Cursor
.\install.ps1 -Target D:\repo    # 指定目标仓库
.\install.ps1 -DryRun            # 只打印计划，不落盘
.\install.ps1 -Source D:\pack    # 指定模板包目录（默认脚本所在目录）
```
```bash
./install.sh --harness qoder --target ~/repo --dry-run --source ~/pack
```

安装器按目录探测目标仓库使用的载体，只装选中的那套；一个都没有时会先询问，**绝不默认全装**。`onePress.lock` 记录实际安装范围，升级时只覆盖已启用的载体。

### 安装产物

| 目标路径 | 内容 | 层级 | 安装条件 |
|----------|------|------|----------|
| `AGENTS.md` / `CLAUDE.md` | 共享 Agent 约束；`CLAUDE.md` 是 `AGENTS.md` 的投影 | harness | 始终 |
| `.agents/skills/onepress-{otest,ui-shadcn}/` | 共享 Otest playbook 与 Tailwind v4 × shadcn/ui v4 Token / 无障碍参考 | harness | 始终 |
| `{cursor,trae,qoder,opencode}/commands/otest-*.md` | 每个载体四个 Otest 薄命令投影 | harness | 选中该载体 |
| `{cursor,trae,qoder,opencode}/hooks.json`、`settings.json`、`opencode.json` | 载体硬护栏配置 | harness | 选中该载体 |
| `cursor/skills/onepress-{otest,ui-shadcn}/` | Cursor 回退投影（共享技能不可发现时使用） | harness | 仅 Cursor |
| `openspec/schemas/onepress-v26/` | `schema.yaml` + 7 个模板（8 文件：`schema.yaml` + 模板） | harness | 始终 |
| `scripts/onepress-otest.{mjs,sh,ps1}` | Otest 内核与跨平台薄垫片 | tooling | 始终 |
| `scripts/onepress-*.mjs`、`scripts/onepress-telemetry.*`、`scripts/sandbox-preflight.spec.ts` | UI lint、技能 lint、Hook guard、遥测、L1 预检 | tooling | 始终 |
| `otest/templates/**` | Otest 配置、Playwright 配置、契约与 seed/smoke/a11y 模板 | tooling | 始终 |
| `.onepress/config.json` | 统一运行时配置，`schemaVersion` 2.6.0 | tooling | 始终 |
| `.onepress/config.schema.json` | 配置的 JSON Schema（`$schema` 指向） | tooling | 始终 |
| `docs/ui-components.md` | 组件注册表模板 | project | 始终（存在即跳过） |
| `onePress.lock` | 版本、安装范围与受管文件清单 | harness | 始终 |

完整写入计划由 `pack/install-plan.tsv` 派生；`pack/manifest.json` 是件数的唯一真相源。TSV 每行固定为 `layer<TAB>source<TAB>target`。

> **2.6.x 兼容说明**：`.onepress/config.json` 是治理/运行时契约（`schemaVersion` 2.6.0）；Otest 执行配置仍由 `otest init` 落到 `.onepress/otest/otest.config.json`（同为 `schemaVersion` 2.6.0）。合并为单文件明确推迟到 2.7，在此之前两份文件同时发布且版本 MUST 保持一致。

### 安装范围自动判定

| 探测结果 | 安装内容 |
|----------|----------|
| 只有 `.qoder/` | 仅 Qoder 资产 |
| 只有 `.opencode/` | 仅 OpenCode 资产 |
| 只有 `.trae/` | 仅 Trae 资产 |
| 只有 `.cursor/` | 仅 Cursor 资产 |
| 多个目录存在 | 对应多套都装 |
| 一个都没有 | 交互询问，**不默认全装** |

未选中的载体：不创建目录、不写文件。`onePress.lock` 的 `harnesses` 记录实际范围（未装为 `false`）。

---

## 二、四载体，一份投影

onePress V2.6.1 只支持**四个**载体。`CLAUDE.md` 是 Claude Code 的投影入口，不是独立载体。

| 载体 | 目录 | 命令 |
|------|------|------|
| Cursor | `.cursor/` | `/otest-init`、`/otest-run`、`/otest-triage`、`/otest-defect` |
| Trae | `.trae/` | 同上四个 |
| Qoder | `.qoder/` | 同上四个 |
| OpenCode | `.opencode/` | 同上四个 |

四端 `otest-*.md` 由共享 SSOT 生成，逐字节一致。已退役的 `op-*`、`openspec-review-change`、`openspec-finish-change` 与旧工作流技能不再随包分发，安装时会被清理。

---

## 三、三平面路由

| 平面 | 归属 | 入口 |
|------|------|------|
| 做什么、何时做 | OpenSpec 2.x | `/openspec`、`/openspec-propose`、`/openspec-apply-change`、`/openspec-verify-change`、`/openspec-archive-change` |
| 怎么把代码写对 | Superpowers | `brainstorming`、`writing-plans`、`test-driven-development`、`using-git-worktrees`、`subagent-driven-development` |
| 长什么样、质量底线 | Tailwind v4 × shadcn/ui v4 + onePress | `onepress-ui-shadcn`、`onepress-ui-lint.mjs`、Otest 四通道 |

变更工件只写 `openspec/changes/<id>/`，严禁写入 `docs/superpowers/`。

---

## 四、tooling 清单

tooling 逻辑项共 **20** 项（`.ps1` 与同名 `.sh` 同计一项；磁盘上共 22 个文件）。件数以 `manifest.json` 的 `counts.tooling` 为唯一真相源。

| 项 | 用途 |
|----|------|
| `scripts/onepress-otest.mjs` | 零依赖 Otest 内核 |
| `scripts/onepress-otest.sh` | POSIX 薄垫片 |
| `scripts/onepress-otest.ps1` | Windows 薄垫片 |
| `scripts/gen-carrier-assets.mjs` | 把共享 SSOT 投影到四载体 |
| `scripts/onepress-ui-lint.mjs` | 语义 Token 与静态无障碍检查 |
| `scripts/onepress-hook-guard.mjs` | 四载体统一硬护栏，命中红线退出码 2 |
| `scripts/onepress-skill-lint.mjs` | `SKILL.md` 体积红线（< 20,000 字节、< 500 行） |
| `scripts/onepress-telemetry.mjs` | 本地 JSONL 遥测内核 |
| `scripts/onepress-telemetry.sh` | POSIX 参数透传垫片 |
| `scripts/onepress-telemetry.ps1` | Windows 参数透传垫片 |
| `scripts/sandbox-preflight.spec.ts` | 可选 L1 预检 |
| `otest/templates/otest.config.json` | Otest 运行时配置 |
| `otest/templates/gitignore` | Otest gitignore 片段 |
| `otest/templates/playwright.config.ts` | Playwright 配置 |
| `otest/templates/contracts/example.contract.ts` | 契约示例 |
| `otest/templates/tests/otest/fixtures.ts` | 共享测试夹具 |
| `otest/templates/tests/otest/guard.spec.ts` | 只读护栏规范 |
| `otest/templates/tests/otest/seed.spec.ts` | seed 规范 |
| `otest/templates/tests/otest/smoke/smoke.spec.ts` | smoke 规范 |
| `otest/templates/tests/otest/a11y/smoke.spec.ts` | 亮/暗双模 WCAG 2.2 AA 规范 |
| `.onepress/config.json` | 统一运行时配置 |

OpenSpec schema 共安装 **8 文件**（`onepress-v26/schema.yaml` + 7 个模板）。

---

## 五、UI 样板（随包分发，不安装）

`pack/ui/` 提供最小参考实现，供目标仓库按需复制：

| 路径 | 用途 |
|------|------|
| `pack/ui/react/`（`components.json`、`registry.json`、`app/globals.css`、`app/page.tsx`、`components/status-card.tsx`） | React 样板，CSS-first OKLCH 令牌与 Idle / Loading / Empty / Error 四态 |
| `pack/ui/vue/`（`components.json`、`registry.json`、`src/style.css`、`src/App.vue`、`src/components/StatusCard.vue`） | Vue 样板，CSS-first OKLCH 令牌与 Reka UI 语义命名 |

两份样板只用语义 Tailwind Token 与 OKLCH CSS 变量，图标按钮带 `aria-label`，表单控件带 label。安装器不会写入这些文件，需要时手工复制。

---

## 六、验证

```bash
openspec validate --all --strict
node scripts/onepress-ui-lint.mjs --root .
node scripts/onepress-skill-lint.mjs
```

Otest 回归：`/otest-init` → `/otest-run` → `/otest-triage` → `/otest-defect`。任何完成声明必须附本次真实命令与退出码。

发布包自身的门禁：

```bash
bash dev/scripts/verify-manifest.sh
bash dev/scripts/verify-carriers.sh
bash dev/scripts/verify-installer-config.sh
bash dev/scripts/run-all-verifications.sh --jobs 4
```

---

## 七、资产分层与升级

| 层级 | 资产 | 升级行为 |
|------|------|----------|
| harness | `AGENTS.md`、`CLAUDE.md`、`agents/`、四载体技能/命令/配置、`openspec/schemas/onepress-v26/` | 全量覆盖（先删旧再写入） |
| tooling | `scripts/`、`otest/templates/`、`.onepress/config.json` | 全量覆盖 |
| project | `docs/ui-components.md`、`openspec/changes/` | 存在即跳过，永不覆盖 |

升级 = 用新版本发布包重跑安装器。`onePress.lock` 的 `version` 决定全新安装或升级；旧版本遗留的受管文件按 lock 清单清理。lock 缺失或损坏按全新安装处理，项目级资产仍受保护。

---

## 八、模板包结构

```text
onePress/                    # 发布包根目录（由 studio/pack/ 生成）
├── README-ch.md            # 中文说明（默认）
├── README.md               # English README
├── AGENTS.md               # 共享 Agent 约束（安装到目标仓库根）
├── CLAUDE.md               # Claude Code 投影（安装到目标仓库根）
├── VERSION                 # 版本号（升级判定基准）
├── manifest.json           # 资产件数与分层的唯一真相源
├── install-plan.tsv        # 由 manifest.json 派生；写入清单与 lock.files 的唯一来源
├── ASSETS.md               # 资产清单（归属层级 + 覆盖策略）
├── INSTALL_PROMPT.md       # AI 安装入口（脚本等价兜底）
├── install.ps1             # Windows 安装器
├── install.sh              # macOS / Linux 安装器
├── shared/commands/        # Otest 命令 SSOT（仅投影，不安装）
├── agents/skills/          # onePress 共享技能
├── {cursor,trae,qoder,opencode}/  # 四载体投影
├── ui/react/               # React 参考样板（随包分发，不安装）
├── ui/vue/                 # Vue 参考样板（随包分发，不安装）
├── scripts/                # 发布包侧 tooling
├── otest/templates/        # Otest 模板
├── .onepress/config.json   # 统一运行时配置
└── openspec-schema/onepress-v26/  # 分发到目标仓库的 schema（8 文件）
```

`blueprint/` 与本方案自己的 `openspec/` 工作区位于**开发仓**，永不进入发布包。

---

## License

MIT
