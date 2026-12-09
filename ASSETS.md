# onePress 资产清单（ASSETS.md）

> 本清单是发布包（SSOT）的归属声明，安装时按此执行覆盖策略。件数以 `manifest.json` 为准。当前版本：2.6.2。

## installer / docs 层（不写入目标仓库）

| 路径 | 归属层级 | 覆盖策略 |
|------|---------|---------|
| `install.ps1` / `install.sh` | installer | 在发布包侧执行；包含探测、写入、自检与报告 |
| `INSTALL_PROMPT.md` | installer | 无脚本时的 AI 等价入口 |
| `install-plan.tsv` | installer | 由 `manifest.json` 派生；安装器据此写 `onePress.lock.files` |
| `manifest.json` | installer | 件数与分层唯一真相源 |
| `ASSETS.md`、`README.md`、`README-ch.md` | docs | 仓库说明，不写入目标仓库 |
| `VERSION` | installer | 发布版本锚点 |

## harness 层（全量覆盖）

| 路径 | 覆盖策略 |
|------|---------|
| `AGENTS.md` / `CLAUDE.md` | 安装到目标仓库根；`CLAUDE.md` 是 `AGENTS.md` 的投影 |
| `agents/skills/onepress-otest/**` | 共享 Otest 技能（`SKILL.md` + 3 份 references） |
| `agents/skills/onepress-ui-shadcn/**` | Tailwind v4 × shadcn/ui v4 Token 与无障碍参考 |
| `{cursor,trae,qoder,opencode}/commands/otest-*.md` | 四载体各 4 个 Otest 薄命令投影 |
| `cursor/skills/onepress-otest/**`、`cursor/skills/onepress-ui-shadcn/**` | Cursor 回退投影 |
| `opencode/opencode.json`、`opencode/agent/ux-architect.md`、`opencode/plugin/onepress-guard.ts` | OpenCode 配置与 Hook 适配 |
| `qoder/settings.json`、`trae/hooks.json`、`cursor/hooks.json` | 三载体硬护栏配置 |
| `openspec-schema/onepress-v26/**`（8 文件：`schema.yaml` + 7 模板） | 安装到 `openspec/schemas/onepress-v26/` |

## tooling 层（全量覆盖）

tooling 逻辑项共 **20** 项（`.ps1` 与同名 `.sh` 同计一项；磁盘上共 22 个文件）。

| 路径 | 用途 |
|------|------|
| `scripts/onepress-otest.mjs` | 零依赖 Otest 内核 |
| `scripts/onepress-otest.sh` | POSIX 薄垫片 |
| `scripts/onepress-otest.ps1` | Windows 薄垫片 |
| `scripts/gen-carrier-assets.mjs` | 四载体投影生成器 |
| `scripts/onepress-ui-lint.mjs` | 语义 Token 与静态无障碍检查 |
| `scripts/onepress-hook-guard.mjs` | 四载体统一硬护栏 |
| `scripts/onepress-skill-lint.mjs` | `SKILL.md` 体积红线 |
| `scripts/onepress-telemetry.mjs` | 本地 JSONL 遥测内核 |
| `scripts/onepress-telemetry.sh` | POSIX 参数透传垫片 |
| `scripts/onepress-telemetry.ps1` | Windows 参数透传垫片 |
| `scripts/sandbox-preflight.spec.ts` | 可选 L1 预检 |
| `otest/templates/otest.config.json` | Otest 运行时配置 |
| `otest/templates/gitignore` | gitignore 片段 |
| `otest/templates/playwright.config.ts` | Playwright 配置 |
| `otest/templates/contracts/example.contract.ts` | 契约示例 |
| `otest/templates/tests/otest/fixtures.ts` | 共享夹具 |
| `otest/templates/tests/otest/guard.spec.ts` | 只读护栏规范 |
| `otest/templates/tests/otest/seed.spec.ts` | seed 规范 |
| `otest/templates/tests/otest/smoke/smoke.spec.ts` | smoke 规范 |
| `otest/templates/tests/otest/a11y/smoke.spec.ts` | 亮/暗双模 WCAG 2.2 AA 规范 |
| `.onepress/config.json` | 统一运行时配置（`schemaVersion` 2.6.0） |
| `.onepress/config.schema.json` | 配置的 JSON Schema（`$schema` 指向） |

## not-installed 层（随包分发，不安装）

| 路径 | 说明 |
|------|------|
| `shared/commands/otest-*.md` | Otest 命令 SSOT，仅用于生成四载体投影 |
| `ui/react/**` | React 四态参考样板，含 `components.json` 与 OKLCH 全局 CSS，按需手工复制 |
| `ui/vue/**` | Vue 四态参考样板，含 `components.json` 与 OKLCH 全局 CSS，按需手工复制 |

## project 层（Protect Local）

| 路径 | 覆盖策略 |
|------|---------|
| `docs/ui-components.md` | 首装初始化为空表；之后只增量追加 |
| `openspec/changes/` | 永不触碰 |
| `docs/design-system/projectbaseline/MASTER.md` | 由 `ui-ux-pro-max` 生成；onePress 只保护不改写 |

## 安装条件

- 未选中的载体：不创建目录、不写文件、不挂载引用；lock 中对应项记 `false`。
- `.agents/skills/openspec-*` 由 OpenSpec CLI 生成并归其所有，安装器只插入技能引用行，不纳入 `onePress.lock`。
- 遥测运行期数据落在 `~/.onepress/telemetry/`，属用户数据、不进 `onePress.lock`。
