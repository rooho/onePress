# Tokens and a11y contract

## 1. Token layers

| Layer | Where | Example |
| --- | --- | --- |
| Primitive | global CSS `@theme inline` | `--color-neutral-500: oklch(0.556 0 0);` |
| Semantic | light / dark blocks | `--background`, `--foreground`, `--primary`, `--muted`, `--border`, `--ring` |
| Component | utility usage in TSX/Vue | `bg-background text-foreground border-border ring-ring` |

Rules:

- Semantic variables are the only values components may consume.
- Dark mode overrides semantic variables under `.dark`; never duplicate component styles per theme.
- Neutral palettes supported by shadcn v4: Neutral, Stone, Zinc, Mauve, Olive, Mist, Taupe.
- Shared variants import `shadcn/tailwind.css`; animation uses `tw-animate-css`.

## 2. Contrast thresholds (WCAG 2.2 AA)

- Normal text: ≥ 4.5:1.
- Large text (≥ 24px, or ≥ 18.66px bold): ≥ 3:1.
- UI component boundaries, icons, focus rings (SC 1.4.11): ≥ 3:1.
- Example: `#6B7280` on `#FFFFFF` is 4.83:1 (pass); on `#121212` it is 3.88:1 (fail). `#9CA3AF` on `#121212` is 7.38:1 (pass).

## 3. Static lint rules (`onepress-ui-lint.mjs`)

| Rule | Detection | Fix |
| --- | --- | --- |
| `raw-color` | hex / `rgb()` / `hsl()` literals in `.tsx`, `.jsx`, `.vue` | replace with semantic token utilities or `var(--token)` |
| `img-alt` | `<img>` without `alt` | add descriptive `alt`, or `alt=""` when decorative |
| `non-semantic-click` | `<div>` / `<span>` with `onClick` or `@click` but no `role`, `tabIndex`, or keyboard handler | use `<button>` / `<a>`, or add role + keyboard handling |
| `form-label` | `<input>` / `<select>` / `<textarea>` without `aria-label`, `aria-labelledby`, `title`, or matching `<label for>` | bind a label with `id` + `for` / `htmlFor` |

The lint is zero-dependency and exits `1` on any finding. `hidden`, `submit`, `button`, and `reset` input types are exempt from `form-label`.

## 4. Runtime dual-mode a11y

- Lane 1 runs `@axe-core/playwright` twice: `page.emulateMedia({ colorScheme: 'light' | 'dark' })`.
- Tags: `wcag2a`, `wcag2aa`, `wcag21aa`, `wcag22aa`.
- Blocking impacts: `critical`, `serious`.
- Findings are attached as `axe-violations` and written to SARIF 2.1.0; `PASS` is impossible while any blocking violation exists.

## 5. shadcn workflow

```bash
npx shadcn@latest info
npx shadcn@latest docs button
npx shadcn@latest add button --dry-run --diff
npx shadcn@latest build
npx shadcn@latest registry validate
```

Never hand-write a component that the registry already provides; drift between local components and registry blocks is a review blocker.
