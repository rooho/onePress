# onePress Agent Guidelines (V2.6.2)

> 本文件随发布包安装到目标仓库根目录，是目标仓库内所有 AI 载体共享的最高优先级工程约束。
> `CLAUDE.md` 是 Claude Code 的投影入口，内容以本文件为准，不得覆盖本文件。

## 优先级（从高到低）

1. 用户显式指令，以及 `openspec/changes/<id>/` 下已确认的工件（proposal / design / specs / tasks）
2. 本文件 `AGENTS.md`
3. `CLAUDE.md`（Claude Code 投影，不得覆盖本文件）
4. 四载体技能与命令（`.agents/skills/`、`.cursor/`、`.trae/`、`.qoder/`、`.opencode/`）
5. 上游 OpenSpec / Superpowers 的默认行为

冲突时高优先级覆盖低优先级；任何载体不得自行发明第二套流程。

## 三平面路由

| 平面 | 归属 | 入口 |
| :--- | :--- | :--- |
| 做什么、何时做 | OpenSpec 2.x | `/openspec`、`/openspec-propose`、`/openspec-apply-change`、`/openspec-verify-change`、`/openspec-archive-change` |
| 怎么把代码写对 | Superpowers | `brainstorming`、`writing-plans`、`test-driven-development`、`using-git-worktrees`、`subagent-driven-development` |
| 长什么样、质量底线 | Tailwind v4 × shadcn/ui v4 + onePress | `onepress-ui-shadcn`、`onepress-ui-lint.mjs`、Otest 四通道 |

- 变更工件只写 `openspec/changes/<id>/`；MUST NOT 写入 `docs/superpowers/`。
- `openspec/config.yaml` 仅由 `openspec instructions` 动态拼接，`context` / `rules` / `operations` 作用域互不混写。
- Quality gates 只认真实命令输出与退出码；软提示不能替代硬门禁。

## 四载体

onePress V2.6.0 只支持四个 AI 编码载体，语义等价、投影同源：

| 载体 | 目录 | 入口 |
| :--- | :--- | :--- |
| Cursor | `.cursor/` | `/otest-init`、`/otest-run`、`/otest-triage`、`/otest-defect` |
| Trae | `.trae/` | 同上 |
| Qoder | `.qoder/` | 同上 |
| OpenCode | `.opencode/` | 同上 |

- 四载体共享 `.agents/skills/onepress-otest` 与 `.agents/skills/onepress-ui-shadcn`。
- 新增载体必须同步投影、Hook 与测试；不得只改文档。

## 硬红线

- MUST NOT 恢复自研冷审 DAG、`review.md`、`review-ledger.md`、`Review-Status` 或 11 工件审批链。
- MUST NOT 使用 `/opsx:*` 命令；统一使用 OpenSpec 2.x 原生技能名。
- MUST NOT 用业务 Shell/PS1 承载业务逻辑；业务逻辑落在 Node `.mjs`，Shell/PS1 只做参数透传薄垫片。
- MUST NOT 提交 `blueprint/` 下的过程文档；MUST NOT 伪造测试或门禁输出。
- UI 变更 MUST 先产出 `ui-spec.md`，只使用语义令牌，并通过亮/暗双模 WCAG 2.2 AA 校验。
- MUST NOT 引入原始色值（`#hex` / `rgb()` / `hsl()`）、内联 `style` 或任意像素类。

## 验证入口

```bash
openspec validate --all --strict
node scripts/onepress-ui-lint.mjs --root .
node scripts/onepress-skill-lint.mjs
```

质量回归走 Otest 四通道：`/otest-init` → `/otest-run` → `/otest-triage` → `/otest-defect`。任何完成声明必须附本次真实命令与退出码。
