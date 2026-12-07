---
name: "openspec-review-change"
description: "[internal] 编码前双轨设计评审门禁（Track A 架构不变式 / Track B L1-L3）"
---

> onepress: 执行本命令时 MUST 先加载技能 `onepress-discipline`（Token 纯净度、四态状态机、无障碍基线、破坏性操作防呆铁律）。

# /openspec-review-change `<change-name>`

编码前双轨评审：Track A（架构与不变式）对 `standard` / `strict` 强制；Track B（UI/UX 与可访问性）仅在存在 UI 信号时激活；`fast` 只跑静态检查。只允许修订 `design.md`、`specs/**`、`plan.md`、`ui-spec.md` 与 `sandbox-preview.html`，**MUST NOT 修改业务代码**。

## 1. 输入与 tier / tracks 路由

1. 读 `openspec/changes/<change>/.openspec.yaml`：
   - `x-tier` 缺省按 `standard`；合法值为 `fast` / `standard` / `strict`。
   - `x-review-tracks` 为 `{arch, ui}` 组成的序列；空序列合法。
2. 按 tier 分流：
   - `fast` → 只运行 `bash scripts/onepress-design-lint.sh --change <change>` 并以退出码 0 结束；MUST NOT 发起 LLM 评审、MUST NOT 生成 `review.md`；目录内遗留的 `review.md` MUST 删除。
   - `standard` → 执行 Track A，`Round-Cap: 2`。
   - `strict` → 执行 Track A，`Round-Cap: 3`；第 3 轮 MUST 记录 `Human-Grant: <approver>, <ISO date>`。
3. UI 信号判定：`x-review-tracks` 含 `ui`，或 `tasks.md` / `design.md` 出现 `.vue` / `.tsx` / `.jsx` / `.css` / `.scss` 扩展名。
   - 有信号 → `Tracks: A+B`，继续 Track B。
   - 无 UI 信号 MUST NOT 生成 `ui-spec.md` 与 `sandbox-preview.html`；`Track B` 记为 `N/A (no ui signal)`。
4. 读评分表 `openspec/schemas/onepress-v26/templates/review-rubric.md`（唯一来源，不得复制锚点）。
5. `Round` = `.review/round-*.md` 数量 + 1；`Round-Cap` 按 tier 取 2 / 3。

## 2. Track A：冷上下文架构评审

> 防迎合协议：提示 MUST 采用中性证伪框架，禁止正向引导与问题数量配额；无可证伪缺陷时 MUST 允许输出 `NO_FINDING` 并首轮通过。每条 P0/P1 的五元组缺任一字段即降级为 P2，不参与阻断计数。

1. 输入（只读）：`proposal.md`、`design.md`、`specs/**/*.md`、`tasks.md`、`plan.md` 与 design-lint Tier B 信号；MUST NOT 读取 `ui-spec.md`、沙箱或生成期对话历史。
2. 有子代理能力时派生零历史子代理；否则新会话 + 仅上传这些输入 + 正文声明"未引用生成历史"（记为 `FALLBACK`）。
3. 按 rubric 的 Track A 五维（不变式可验证性、契约一致性、边界与失败模式、可回滚性、验证可复算性）逐条评估。
4. 每条 P0/P1 MUST 记录 `{id, severity, artifact_line_anchor, concrete_counterexample, falsification_check}`；缺 `falsification_check` 或纯属措辞偏好 MUST 降级为 P2。
5. 主判据：`P0 = 0 且 P1 = 0`。

## 3. Track B：L1 确定性预检

1. 探测 `npx playwright --version` 与 `@axe-core/playwright`。任一缺失 → `L1: SKIP（<原因>）`，跳到 L2，**不得**执行 `npm install`。
2. 将 rubric 第 6 节脚本写入 `openspec/changes/<change>/.review/sandbox-preflight.spec.ts`。
3. 运行：

   ```bash
   SANDBOX_PATH=openspec/changes/<change>/sandbox-preview.html \
     npx playwright test openspec/changes/<change>/.review/sandbox-preflight.spec.ts
   ```

4. 报告写入 `.review/l1-report.json`。失败项按 offending selector 修订 `ui-spec.md` / 沙箱后重跑，本轮计入 `Round`。
5. 断言范围：WCAG 2.2 A/AA 零 violations、热区 ≥44×44（行内文本链接豁免）、375/768/1024/1280 零横向溢出、变量声明块外零 Hex、零 Emoji、CLS <0.1（代理指标）。

## 4. Track B：L2 冷上下文盲审

1. 输入（只读）：`proposal.md`、`design.md`、`specs/**/*.md`、`tasks.md`、`plan.md`、`ui-spec.md`、`sandbox-preview.html`、`MASTER.md`、`review-rubric.md`。有子代理能力时派生零历史子代理；否则新会话 + 仅上传这些输入 + 正文声明"未引用生成历史"（`L2: FALLBACK`）。
2. 按 rubric 第 1–4 节评估：P0–P3、62 类 Slop 摘要。
3. **每条 P0/P1 finding MUST 含证据列**（`ui-spec.md` 章节、DOM 选择器或 `artifact_line_anchor`）；无证据标记 `no-evidence`，不计分、不阻断。
4. 记录 `Critique <x>/40` 与 `Audit <y>/20`，标注 `observation`（本阶段不单独阻断）。
5. 主判据：`P0 = 0 且 P1 = 0`。

## 5. Track B：L3 人类批注与契约锁定

1. 打开 `sandbox-preview.html`，提示 `Alt/⌘ + Click` 点选元素；批注器复制"选择器 + 类名 + HTML 片段 + 批注"。
2. 批注经 `/openspec-update-change <change-name> "<批注>"` 回写到 `ui-spec.md` 与沙箱；回写后 MUST 把 `ui-spec.md` 第 3 行重置为 `> Review-Status: PENDING`，删除已有 `review.md`，再重跑 L1/L2。
3. **只有人类**可把 `ui-spec.md` 第 3 行改为 `> Review-Status: APPROVED`；Agent MUST NOT 自签，`review.md` 记录 approver 与日期。

## 6. 轮次、R2 冻结与熔断

- 每轮写 `.review/round-<n>.md`，字段固定为 `Round` / `Tier` / `Tracks` / `Scope` / `Base` / `Human-Grant` / `Saturation` / `Conclusion`。
- R2 MUST 记录 `Scope: diff-only`，只接收 R1 未关闭 P0/P1 与修订 diff；MUST NOT 新增 R1 未登记的 P2。
- R1 清零 P0 后，若 `design.md` 与 `specs/**` 的 `Δ_t < 0.08` 且未触及契约或不变式章节，MUST 直接收敛，不再发起 R2。
- 超过 `Round-Cap`、新增 P0 数 ≥ R1 关闭数或同章节指纹回环 → 结论 `ESCALATE`，写 `.review/decision-card.md`，MUST NOT 生成 `review.md`。
- `strict` 第 3 轮缺少 `Human-Grant` MUST NOT 继续评审。

## 7. 写评审记录

- 仅当 `P0 = 0`、`P1 = 0`（Track B 还需人类 `Review-Status: APPROVED`）时，才写 `openspec/changes/<change>/review.md`。
- `review.md` 使用 `openspec/schemas/onepress-v26/templates/review.md`，必须包含 `Result` / `Tier` / `Tracks` / `Round` / `Round-Cap` / `Saturation` / `P0`–`P3` / 哈希 / `Reviewed-At`。
- FAIL 与 `ESCALATE` 轮次 MUST NOT 生成 `review.md`；已有旧 `review.md` MUST 删除，避免 DAG 误放行。
- `review.md` 是 `review` 工件的产物；存在即表示 apply 解锁。
- 项目级台账 `openspec/review-learnings.md` 只能由人类裁决后手工写入；Agent MUST NOT 自动追加或学习。

## 8. 版本绑定与失效

- 通过后计算 `sha256sum`（或 `shasum -a 256`）记录 `design-sha256`、`specs-sha256`、`plan-sha256`；Track B 追加 `ui-spec-sha256`、`sandbox-sha256`。
- 任一被绑定的文件后续变化 → `review.md` 失效：删除 `review.md`，`Review-Status` 重置 PENDING，重跑本命令（只需增量复审变更章节）。
- `bash scripts/onepress-review-lint.sh --change openspec/changes/<change>` 会复算 tier、tracks、轮次、五元组与哈希；apply 前必须退出 0。

## 9. 失败处置

- `P0` 或 `P1` 存在 → 本轮 `FAIL`，只写 `.review/round-<n>.md`；修订后重跑，超过 `Round-Cap` 仍未收敛 → `ESCALATE`。
- `L1: SKIP` 不阻断，但 MUST 在轮次记录写明原因与代理风险。
- 评审全程 MUST NOT 写业务代码、MUST NOT 执行 `npm install`、MUST NOT 发起网络请求。
- 结束后提示：`review.md` 不存在或 `Result` 非 `PASS`/`SKIP` 时，`/openspec-apply-change` MUST NOT 启动。
