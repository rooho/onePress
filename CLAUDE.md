# CLAUDE.md — onePress V2.6.0

本文件是 Claude Code 的投影入口，内容以 `AGENTS.md` 为准。Claude Code 不是独立载体，不额外维护一套流程。

## 优先级

1. 用户显式指令与 `openspec/changes/<id>/` 工件
2. `AGENTS.md`
3. 本文件
4. 四载体技能与命令

## 关键路由

- 生命周期与规范事实：OpenSpec 2.x，统一入口 `/openspec`，禁止 `/opsx:*`。
- 工程纪律：Superpowers（brainstorming → writing-plans → TDD → 子代理评审）。
- UI 与质量：`onepress-ui-shadcn` + `onepress-ui-lint.mjs` + Otest 四通道。

## 红线

- 不恢复 review DAG、`review.md`、`review-ledger.md`、`Review-Status` 或哈希审批。
- 不用业务 Shell/PS1 承载业务逻辑。
- 不提交 `blueprint/` 过程文档。
- 不伪造验证输出；所有结论必须附真实命令与退出码。

完整约束见 `AGENTS.md`。
