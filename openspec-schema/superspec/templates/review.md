# Review — `<change-name>`

> This file is the `review` DAG artifact. It is written only when the
> review converges (`Result: PASS`). Failed and `ESCALATE` rounds live in
> `.review/round-<n>.md`; `fast` changes never produce this file.

- **Result**: `PASS` | `SKIP (fast tier)`
- **Tier**: `fast` | `standard` | `strict`
- **Tracks**: `A` | `A+B` | `none`
- **Round**: `<n>` / `<cap>`
- **Round-Cap**: `0` | `2` | `3`
- **Track A**: `PASS` | `FAIL` | `SKIP (fast tier)`
- **Track B**: `PASS` | `FAIL` | `N/A (no ui signal)`
- **L1**: `PASS` | `FAIL` | `SKIP (<reason>)` | `N/A (no ui signal)`
- **L2**: `PASS` | `FAIL` | `SKIP` | `FALLBACK (<reason>)` | `N/A (no ui signal)`
- **L3**: `APPROVED (<approver>, <ISO date>)` | `N/A (no ui signal)`
- **Saturation**: `Δ_t=<float> early-stop=<yes|no>`
- **P0**: `0`  **P1**: `0`  **P2**: `<n>`  **P3**: `<n>`
- **Critique**: `<x>/40 (observation)`
- **Audit**: `<y>/20 (observation)`
- **design-sha256**: `<64 hex chars>`
- **specs-sha256**: `<64 hex chars>`
- **plan-sha256**: `<64 hex chars>`
- **ui-spec-sha256**: `<64 hex chars | N/A (no ui signal)>`
- **sandbox-sha256**: `<64 hex chars | N/A (no ui signal)>`
- **Review-Status**: `APPROVED` | `N/A (no ui signal)`
- **Reviewed-At**: `<ISO timestamp>`

## Findings

| # | Track | 级别 | artifact_line_anchor | concrete_counterexample | falsification_check | 建议 |
|---|-------|------|----------------------|-------------------------|----------------------|------|
| 1 | `A` / `B` | `P0`–`P3` |  |  |  |  |

## 结论

`PASS`：P0 = 0、P1 = 0；Track B 激活时人类已批准；被绑定的哈希与当前文件一致。

`SKIP (fast tier)`：仅用于门禁记录；`fast` 变更 MUST NOT 生成本文件。

## 失效规则

`design.md`、`specs/**` 或 `plan.md` 任一变化即会使本文件失效；Track B 激活时
`ui-spec.md` 与 `sandbox-preview.html` 同样绑定。失效后删除 `review.md`，
把 `ui-spec.md` 第 3 行重置为 `> Review-Status: PENDING`，重新运行 `review` 工件。
复审只需覆盖变更章节。
