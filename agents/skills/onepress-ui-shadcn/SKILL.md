---
name: onepress-ui-shadcn
description: Use when designing, implementing, or reviewing UI with Tailwind CSS v4 and shadcn/ui v4, including design tokens, components, registry, and dual-mode accessibility. Triggers include UI component work, token changes, shadcn add/build, and a11y review.
metadata:
  onepress-version: "2.6.1"
---

# onePress UI × shadcn

UI work follows a fixed contract: Tailwind CSS v4 CSS-first tokens, shadcn/ui v4 components, and WCAG 2.2 AA in both light and dark modes. Never invent a parallel design system.

## Routing

- **Design tokens / theme** → OKLCH CSS variables declared with `@theme inline`; `tailwind.config` stays empty in `components.json`.
- **Component source** → query the project first with `shadcn info`, `shadcn docs`, or `shadcn add --dry-run --diff`; do not guess component APIs.
- **Reusable blocks** → distribute through `registry.json`, then run `shadcn build` and `registry validate`.
- **Vue / Nuxt** → `shadcn-vue` + Reka UI with the same Tailwind v4 tokens and registry pattern.
- **AI clients** → Cursor / OpenCode use `shadcn mcp init --client <client>`; Trae / Qoder merge `references/trae-mcp.json` or `references/qoder-mcp.json` into the client MCP config (pinned `shadcn@4.23.0`, review before enabling).

## Hard rules

- No raw color literals in components: no hex, `rgb()`, `rgba()`, `hsl()`, `hsla()`. Use semantic tokens such as `bg-background`, `text-foreground`, `border-border`, `text-muted-foreground`.
- Every image needs `alt`; decorative images use `alt=""`.
- Clickable elements must be semantic (`button`, `a`) or carry `role`, keyboard handling (`onKeyDown` / `@keydown`), and `tabIndex`.
- Every form control needs a label: `aria-label`, `aria-labelledby`, or an `id` matched by `<label for>` / `htmlFor`.
- Light and dark must both pass: body text contrast ≥ 4.5:1; large text and non-text boundaries / focus rings ≥ 3:1.
- Zero Critical or Serious axe violations. Never downgrade or waive them manually.

## Verification

Run both layers before claiming UI work is done:

```bash
node scripts/onepress-ui-lint.mjs
cd dev/postdeploy && npx playwright test tests/otest/a11y
```

The static check is deterministic and blocking. The runtime check drives `@axe-core/playwright` in `light` and `dark`; failures must be reported to SARIF 2.1.0, not hand-waved away.

## References

- `references/tokens-and-a11y.md`
