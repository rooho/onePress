# onePress

> An OpenSpec × Superpowers × Tailwind/shadcn bridge toolkit — install a **complete frontend workflow** into any repository with a single prompt.

onePress targets teams with **no dedicated designer**, where developers drive the work. It solves four concrete problems:

1. **Design by guesswork** → a four-layer UI foundation (knowledge baseline / seven-section contract / clickable sandbox / component registry) plus a default stack (React + Tailwind + shadcn) turns design into auditable artifacts. Foundation and stack: **§2**. Can it design UI on its own: **§2.3**. The full UI path: **§2.4**.
2. **Delivery by vibes** → a single-file `sandbox-preview.html` locks colour, type, density and motion — with four-state and Light/Dark toggles — before any production component is written.
3. **Quality by willpower** → eight UI gates (token purity + WCAG contrast + anti-patterns + touch targets + a11y + pure-logic state tests + human checks) executed by `scripts/onepress-gate.sh`; the plan stage is checked by `scripts/onepress-plan-lint.sh` (plan + design + tasks); the execution stage enforces TDD, root-cause debugging and fresh evidence; verification requires `verification-evidence.md` with a cold-context code review, checked by `scripts/onepress-evidence-lint.sh`.
4. **Black-box runs** → `scripts/onepress-telemetry.sh` writes local-only JSONL events (install / gate / evidence / verify / step) under `~/.onepress/telemetry/`, with privacy-first opt-out (privacy denials always win; real CI platforms are skipped unless `ONEPRESS_TELEMETRY_FORCE=1`; local AI agents are recorded even when `CI=true`), a 2,048 B per-line cap, a payload allow-list and zero network access. `status`, `show --last N`, `report` and `export --format otlp-json` all run offline. M1 installs **no hooks**.

First-class support for four harnesses: `.qoder/`, `.opencode/`, `.trae/` and `.cursor/`. Zero runtime dependencies — any model with file read/write access can install it.

Otest v2.6.0 adds four independent commands (`/otest-init`, `/otest-run`, `/otest-triage`, `/otest-defect`) backed by a zero-dependency Node 22+ kernel, targets Playwright 1.65, and supports an optional Chrome DevTools Protocol backend via `OTEST_CDP_ENDPOINT`. Otest tooling has 12 logical items, including `scripts/onepress-otest.mjs`, `scripts/onepress-otest.sh`, `scripts/onepress-otest.ps1`, `scripts/gen-carrier-assets.mjs`, `otest/templates/otest.config.json`, `otest/templates/gitignore`, `otest/templates/playwright.config.ts`, `otest/templates/contracts/example.contract.ts`, `otest/templates/tests/otest/fixtures.ts`, `otest/templates/tests/otest/guard.spec.ts`, `otest/templates/tests/otest/seed.spec.ts`, `otest/templates/tests/otest/smoke/smoke.spec.ts`, and `otest/templates/tests/otest/a11y/smoke.spec.ts`. v2.6.0 also ships the `onepress-ui-shadcn` skill (Tailwind v4 × shadcn/ui v4 tokens plus a WCAG 2.2 AA reference) and `scripts/onepress-ui-lint.mjs`.

**Release support matrix (v2.6.0):** Linux is verified locally with the full `run-all-verifications.sh` suite. macOS and Windows are declared **STATIC-VERIFIED (No Remote Runner)** — `.github/workflows/ci.yml` keeps the three-OS matrix and is validated for YAML structure, but no remote runner evidence is attached to this release. GATE-V26-05A is the blocking local gate; GATE-V26-05B is non-blocking.

---

## Prerequisites

| Item | Requirement |
|------|-------------|
| Target repo | git initialized |
| OpenSpec CLI | `npm install -g @fission-ai/openspec@latest` (**>= 2.0.0**; on 1.x use onePress v1.1.0 instead) |
| UI design foundation (optional) | `npm install -g ui-ux-pro-max-cli` + `uipro init --ai <harness> --offline`, or pass `--ui-ux-pro-max install` at install time (default `skip`); when absent it reports `SKIP` and falls back to hand-filled contracts |
| AI assistant | Qoder / OpenCode / Trae / Cursor / any agent with file and command access |
| Otest runtime | Node.js 22+; Playwright 1.65+ for isolated-retry acceptance |

---

## 1. Install (one command)

Clone the pack, then run the matching script **at the target repo root**:

```powershell
# Windows (PowerShell 5.1+)
.\install.ps1
```
```bash
# macOS / Linux
./install.sh
```

Common options (equivalent on both sides):

```powershell
.\install.ps1 -Harness qoder     # Qoder only (default auto: detect .qoder/ / .opencode/ / .trae/ / .cursor/)
.\install.ps1 -Harness trae,cursor  # Trae + Cursor only
.\install.ps1 -Target D:\repo    # explicit target repo
.\install.ps1 -DryRun            # print the plan, write nothing
.\install.ps1 -Source D:\pack    # pack directory (default: the script's directory)
.\install.ps1 -UiUxProMax install  # also install the optional design-retrieval layer (default: skip, no network)
```
```bash
./install.sh --harness qoder --target ~/repo --dry-run --source ~/pack
./install.sh --ui-ux-pro-max install
```

The script does six things in one go: **detect harness → layered write → align OpenSpec config → write `onePress.lock` → self-check → report**. "Align config" means: create `openspec/config.yaml` (`schema: onepress-v26`) when missing, rewrite only that line when the value is wrong (CRLF preserved), and run `openspec init --tools qoder|trae|cursor` automatically when the corresponding `.qoder/commands/`, `.trae/commands/` or `.cursor/commands/` is empty. Checks cover layout, verbatim content, all schema files, `schema: onepress-v26`, top-level `rules`, non-empty commands with reference lines, and lock/scope consistency; any failure aborts with a reason. Exit code `0` = success, `1` = failure. Nothing to verify by hand.

> Measured: `openspec init` does **not** overwrite an existing `config.yaml`, so the order "align config → init → mount" is safe. Use `-NoInit` / `--no-init` to disable the automatic init.

> Telemetry is opt-out: pass `--no-telemetry` (bash) / `-NoTelemetry` (PowerShell) to skip the installer's `install.start` / `install.finish` events. It only affects this install run; runtime tooling keeps its own telemetry settings (`onepress-telemetry.sh status` reports the effective state).

Downloaded the script only, no pack? It shallow-clones automatically:

```powershell
.\install.ps1 -Repo https://github.com/rooho/onePress.git -Ref main
```
```bash
./install.sh --repo https://github.com/rooho/onePress.git --ref main
```

> Prefer no script? Hand the full `INSTALL_PROMPT.md` to any file-capable agent; it runs the same five sections and produces byte-identical output.

### Install scope is detected automatically

The script detects which AI coding environment the target repo uses and **installs only that one** — no manual flag needed:

| Detection | What gets installed |
|-----------|---------------------|
| only `.qoder/` | Qoder assets only |
| only `.opencode/` | OpenCode assets only |
| only `.trae/` | Trae assets only |
| only `.cursor/` | Cursor assets only |
| several present | every detected harness |
| none present | asks which to use (Qoder / OpenCode / Trae / Cursor / all) — **never installs all by default**; pass `-Harness` / `--harness` for unattended runs |

The unselected harness gets no directory created and no files written. `onePress.lock`'s `harnesses` records the actual scope (`false` for the one not installed), and upgrades only overwrite the enabled harness.

### What gets installed

| Target path | Contents | Layer | Installed when |
|-------------|----------|-------|----------------|
| `.opencode/` | `opencode.json`, `agent/ux-architect.md`, `commands/op-*.md` (14), `commands/openspec-review-change.md`, `commands/openspec-finish-change.md`, `skills/superpowers-tdd/` | harness | OpenCode selected |
| `.qoder/skills/onepress-discipline/SKILL.md` | Thirteen iron rules (contract / triage / retrieval / sandbox / gates / token / states / a11y / anti-mistake / pre-code review / TDD + root-cause / verification locks / task + design contract) + TDD discipline | harness | Qoder selected |
| `.agents/skills/openspec-*/SKILL.md` (12) | OpenSpec 2.0 workflow skills; one reference line added after frontmatter, body untouched | harness | always (shared by all harnesses) |
| `.agents/skills/onepress-{otest,ui-shadcn}/` | onePress-managed shared skills: Otest playbooks; Tailwind v4 × shadcn/ui v4 tokens + a11y reference (Cursor also receives a projection) | harness | always |
| `.trae/skills/onepress-discipline/SKILL.md` | Thirteen iron rules + TDD discipline (Trae carrier) | harness | Trae selected |
| `.trae/commands/openspec-review-change.md` | onePress-managed review command (internal; user entry `/op-review`) | harness | Trae selected |
| `.trae/commands/openspec-finish-change.md` | onePress-managed combined closeout (internal command; user entry `/op-finish`) | harness | Trae selected |
| `.cursor/skills/onepress-discipline/SKILL.md` | Thirteen iron rules + TDD discipline (Cursor carrier) | harness | Cursor selected |
| `.cursor/commands/openspec-review-change.md` | onePress-managed review command (internal; user entry `/op-review`) | harness | Cursor selected |
| `.cursor/commands/openspec-finish-change.md` | onePress-managed combined closeout (internal command; user entry `/op-finish`) | harness | Cursor selected |
| `openspec/schemas/onepress-v26/` | `schema.yaml` + 15 templates incl. `ui-spec.md`, `review.md`, `review-ledger.md`, `review-rubric.md`, `verification.md`, `code-reviewer.md` (16 files) | harness | always |
| `onePress.lock` | Version, install scope, protected assets | harness | always |
| `docs/ui-components.md` | Component registry template (four columns, empty tables on first install) | project | always |

> Commands have two layers: the **contract layer** is 12 `openspec-*` skills plus 2 onePress-managed internal commands (`openspec-review-change`, `openspec-finish-change`, described as `[internal]`); the **user layer** is 14 flat entries `/op-<key>` (`/op-propose`, `/op-explore`, `/op-new`, `/op-continue`, `/op-ff`, `/op-update`, `/op-apply`, `/op-verify`, `/op-finish`, `/op-sync`, `/op-archive`, `/op-bulk-archive`, `/op-onboard`, `/op-review`). Each file forwards to exactly one fixed target; `/op-finish` runs the combined closeout (verify-report → verify → finalize) and `/op-review` runs the design review. No prefix inference: an unknown key fails. `commands/one.md` and `commands/o.md` are retired and removed on install.

> `docs/design-system/projectbaseline/MASTER.md` is generated **once** by the optional `ui-ux-pro-max` skill. onePress protects it on install/upgrade but never creates or rewrites it.

---

## 2. UI design foundation and default stack

Three questions answered here: **what the foundation is made of**, **which stack is assumed**, and **whether it can design UI and interaction by itself**.

### 2.1 The foundation is four artifacts, not a component library

onePress ships no UI kit and does not aim at "a page that looks acceptable". UI design is decomposed into four auditable, versionable artifacts:

| Layer | Artifact (inside the target repo) | Role | Produced by | When missing |
|-------|-----------------------------------|------|-------------|--------------|
| Knowledge | `docs/design-system/projectbaseline/MASTER.md` | Single project-wide baseline: palette, type, density, motion, anti-patterns | `ui-ux-pro-max` once (`--design-system --persist`); onePress only protects it | Degrades to a hand-built baseline with human-supplied values |
| Contract | `openspec/changes/<change>/ui-spec.md` | **Single source of truth for UI**, seven mandatory sections | The `design` artifact (`/op-continue`), only when `**UI Change**: yes` | Gate 0 FAILs and `/op-apply` will not start |
| Visual surface | `openspec/changes/<change>/sandbox-preview.html` | Single-file preview (inline CSS + JS): four states × Light/Dark, `data-review-id`, `Alt/⌘ + Click` Pin-to-AI annotator | Same as above | Review loses its visual reference; gates 0 / 8 cannot pass |
| Reuse | `docs/ui-components.md` | base / domain component registry (name / path / archetype / props) | Initialised empty on install, appended by `/op-archive` | Every component is rebuilt from scratch |

The seven sections are fixed: (1) component hierarchy, (2) design tokens (16 channels), (3) four-state matrix, (4) breakpoints and typography, (5) hit areas and micro-motion, (6) industry anti-pattern blacklist, (7) sandbox requirements.

Process constraints come from the `onepress-discipline` skill: 13 iron rules + eight gates (0 / 0.5 / 1–8) + three-level pre-code review (L1 deterministic preflight → L2 cold-context review → L3 human sign-off).

**Three hard boundaries**: the UI contract lives only in `ui-spec.md` and must never be written back to `design.md`; any edit to `ui-spec.md`, the sandbox or `plan.md` invalidates `review.md`; `Review-Status: APPROVED` may only be set by a human, never by the agent.

### 2.2 Default stack

| Dimension | Default | Enforced |
|-----------|---------|----------|
| Component shape | React + TSX, `features/<feature>/container.tsx` + `view.tsx` | Views are 100% props-driven; Stage 1 writes production components directly, never transpiled from sandbox HTML |
| Styling | **Tailwind (v4 preferred)** | No inline styles, no `#hex`/`rgb()`/`hsl()`, no arbitrary pixels (`p-[13px]`) |
| Components | **shadcn/ui + Radix** | Keep `focus-visible:ring-2`; destructive actions need `<AlertDialog variant="destructive">`; every result needs a `toast` |
| Tokens | 16 semantic channels + matching foregrounds | `On *` roles rename to `--primary-foreground` etc., `--color-on-*` forbidden; declare variables in `:root` / `.dark` and map them in `@theme inline` |
| Dark mode | Background `#0F172A`, Card `#111827`, Muted FG `#CBD5E1`, Border `#334155`; Ring picked at ≥3:1 against the dark background | Body contrast ≥4.5:1; large text and control borders ≥3:1 |
| Icons | `@phosphor-icons/react` (Heroicons / Lucide accepted) | One stroke weight site-wide; Emoji as icons is forbidden |
| Type | Google Fonts `<link>`, heading + body pair | Body 16px / line-height 1.5 |
| Motion | Tailwind transitions 150–250ms | Hit areas ≥44×44px, ≥8px apart; `motion-reduce:` required; no GSAP unless already in `package.json` |
| Tests | Logic-only TDD (vitest / pytest / npm test) | No RTL / DOM snapshots; states and visuals are checked by eye against the sandbox |

No framework lock-in: Next.js, Vite or Remix all work — only the layering and class conventions above are required. Note that gates 2/5/6 are **regex and heuristic scans** over `.tsx/.vue` files and any CSS containing `:root`/`.dark`; they look for Tailwind/shadcn signals (`cursor-pointer`, `size-11`, `focus-visible:ring`, `duration-*`). A repo that does not follow those conventions must align them first, or the gates will keep reporting false FAILs.

Optional enhancements (absent ⇒ `SKIP`, no network, no `npm install`, install verdict unchanged):

| Enhancement | Provides | How to enable |
|-------------|----------|---------------|
| `ui-ux-pro-max` | Design retrieval and baseline generation (`--design-system` / `--domain ux` / `--stack shadcn`); needs Node.js + Python3 | `./install.sh --ui-ux-pro-max install`, or `npm install -g ui-ux-pro-max-cli` + `uipro init --ai <harness> --offline` |
| `playwright` + `@axe-core/playwright` | L1 preflight: four states × two themes (8 views), WCAG, hit areas, overflow, CLS proxy | Install yourself; when missing `/op-review` records `L1: SKIP` without blocking |

### 2.3 Can it design UI and interaction on its own?

**Yes — as constraint-driven generation, not free-form art direction.**

It can:

- derive page archetypes (Bento Grid / Swiss Grid 12–16 columns / Dashboard-Grid …) and the Container/View boundary from a requirement;
- produce Light/Dark values for all 16 token channels, with dark mode converged by a fixed strategy rather than random colour;
- define Idle / Loading / Empty / Error for every data component, plus submitting locks, destructive confirms and toast feedback;
- specify breakpoint rules, long-string wrapping and Chip/Badge `+n` disclosure to prevent layout breakage;
- fix hit areas (≥44×44px), press/hover timing (150 / 200–250ms), easing and `prefers-reduced-motion` fallbacks;
- extract an industry anti-pattern blacklist as a veto list;
- emit a clickable single-file sandbox and turn the same contract into production components.

It does not:

- create brand visuals from scratch (logo, illustration, imagery, tone of voice);
- reproduce a Figma file pixel for pixel (without one, values come from `MASTER.md` and retrieval results, never from vibes);
- sign off for you (L3 is human-only `APPROVED`);
- write DOM/RTL snapshot tests (four-state acceptance is a visual check against the sandbox).

Degradation: when `ui-ux-pro-max` is missing it prints `SKIP: ui-ux-pro-max 不可用`, and the seven sections are filled by hand — **values must still come from `MASTER.md`, retrieval results or explicit human input; guessing colours, type or spacing is forbidden**. Requirements with `**UI Change**: no` never enter this flow.

### 2.4 The complete UI path

```text
requirement
 ├─ 1 triage    /op-new <change>          → proposal.md first line: **UI Change**: yes
 ├─ 2 baseline  read MASTER.md; if absent run --design-system once (or build by hand)
 ├─ 3 retrieve  search.py --domain ux  +  search.py --stack shadcn (2–5 English words each)
 ├─ 4 contract  /op-continue              → ui-spec.md, seven sections + Review-Status: PENDING
 ├─ 5 sandbox   same call                  → sandbox-preview.html (four states × two themes)
 ├─ 6 review    /op-review <change>       → L1 preflight → L2 blind review → L3 human annotations
                                           → review.md (P0=P1=0 + three sha256)
 ├─ 7 implement /op-apply                 → Stage 1 view → Stage 2 wire the container
 └─ 8 verify    /op-verify → /op-archive  → eight gates + sandbox parity → registry append
```

Shortest command sequence:

```text
/op-new feat-261121-001-order-list
/op-continue            # one artifact per call: design (ui-spec + sandbox), specs, tasks, plan, review
/op-review feat-261121-001-order-list
/op-apply
/op-verify
/op-archive
```

The three retrieval commands (`--json` for scripts, optional for humans):

```bash
# baseline: once per project
python3 .qoder/skills/ui-ux-pro-max/scripts/search.py \
  "B2B SaaS analytics dashboard data_heavy modern clean" \
  --design-system --variance 4 --motion 3 --density 8 \
  --persist -p "ProjectBaseline" --output-dir "./docs"

# step 1: semantic UX (interaction, a11y, overflow)
python3 .qoder/skills/ui-ux-pro-max/scripts/search.py "keyboard focus dialog accessible" --domain ux

# step 2: stack implementation (Shadcn / Tailwind)
python3 .qoder/skills/ui-ux-pro-max/scripts/search.py "data table empty state shadcn" --stack shadcn
```

> Replace `.qoder/` with the harness actually installed (`.cursor/`, `.trae/`, `.opencode/`).

### 2.5 Common mistakes

| Mistake | Correct move |
|---------|--------------|
| Editing colours/spacing inside the sandbox | Edit section 2 of `ui-spec.md`, regenerate the sandbox, then re-run L1/L2 |
| Writing UI requirements into `design.md` | `ui-spec.md` is the single source of truth |
| Flipping `Review-Status` to APPROVED by hand | Human reviewers only; an agent signature is invalid |
| Changing the contract without re-reviewing | Any change to contract/sandbox/plan invalidates `review.md` |
| Papering over with Emoji or grey-on-grey | Icons come from Phosphor/Heroicons/Lucide; a blacklist hit is gate 7 FAIL |

---

## 3. The full development workflow

From zero to archive in 7 steps. **All `/openspec-*` skills run at the target repo root** (the directory containing `openspec/`; OpenSpec 2.0 skills delivery).

| Step | Command | You provide | Output | Pass criteria |
|------|---------|-------------|--------|---------------|
| 1 New change | `/op-new <change>` | Feature description | `proposal.md` (with the `**UI Change**` verdict) | proposal written |
| 2 Complete planning | `/op-continue` ×N or `/op-ff` | — | `brainstorm.md`, `design.md` (+ `ui-spec.md` / `sandbox-preview.html`), `specs/`, `tasks.md`, `plan.md` | `openspec validate --strict` and plan-lint pass; seven sections complete; sandbox opens in Light/Dark |
| 3 Design review | `/op-review <change>` | Human annotations (L3) | `review.md` (`Result: SKIP` for non-UI) | `P0 = 0`, `P1 = 0`, `Review-Status: APPROVED`, review-lint passes |
| 4 Implement | `/op-apply` | — | Code + `apply.md` | `review.md` exists with Result PASS/SKIP; TDD evidence (RED→GREEN→REFACTOR); sandbox parity (Light + Dark) |
| 5 Collect evidence | `/op-continue` (verify-report) or `openspec instructions verify-report --change <change>` | — | `verification-evidence.md`, `code-review-packet.md` (human mode only) | Fresh command output, `Critical: 0`, `Important: 0`, evidence-lint passes |
| 6 Verify | `/op-verify` | — | `verify.md` | Evidence report cited; all eight UI gates green, no CRITICAL |
| 7 Archive | `/op-archive` | — | Main specs updated, `finalize.md`, archived dir | Components appended to registry |

### Step 1 — New change `/op-new`

```text
/op-new feat-261103-001-user-role-permission
```

What happens:

1. A change directory and `proposal.md` skeleton are created (why, what, affected capabilities);
2. `**UI Change**: yes|no` is decided from three rules (routes/pages; table columns, form fields or state display; destructive interactions) and written on the first line of `proposal.md`;
3. `ui-spec.md` and the sandbox are **not** produced here — the UI contract is generated by the `design` artifact in step 2.

### Step 2 — Complete planning artifacts `/op-continue` / `/op-ff`

onepress-v26 defines 11 DAG artifacts; `/op-continue` produces **one per invocation**:

```text
brainstorm → proposal → design → specs → tasks → plan → review → apply → verify-report → verify → finalize
```

`ui-spec.md` / `sandbox-preview.html` are **conditional outputs of the `design` artifact, not standalone DAG artifacts** (only when `**UI Change**: yes`). `review` is a real DAG artifact after `plan`, and `apply` depends on it.

| Artifact | Purpose |
|----------|---------|
| `brainstorm.md` | Options compared, decision recorded |
| `proposal.md` | Why, what, affected capabilities |
| `design.md` | Decisions (D1…Dn) + risks (UI contract lives in `ui-spec.md`) |
| `ui-spec.md` / `sandbox-preview.html` | **Conditional, not a DAG artifact**: seven-section UI contract + single-file sandbox, produced by `design` only when `**UI Change**: yes` |
| `specs/<capability>/spec.md` | Delta spec: `### Requirement:` + `#### Scenario:` (GIVEN/WHEN/THEN) |
| `tasks.md` | Atomic checkable tasks |
| `plan.md` | 2–5 minute micro-steps + Spec / Global Constraints / Review Focus / Evidence Map / File Structure / Files / Interfaces / Self-Review; run plan-lint after writing |
| `review.md` | Pre-apply review receipt: `Result: PASS` (P0=0, P1=0, human-approved) or `Result: SKIP` (non-UI); records three contract hashes |
| `apply.md` / `verify.md` / `finalize.md` | Implementation receipt / verification report / closeout receipt |

`review.md` is written only when the review converges; failed rounds go to `.review/round-<n>.md`. Any change to `ui-spec.md`, the sandbox or `plan.md` invalidates `review.md` and forces a re-review.

Generate all planning artifacts at once: `/op-ff`. Proposal only: `/op-propose`. Discussion without writing files: `/op-explore`.

### Step 3 — Design review `/op-review`

```text
/op-review feat-261103-001-user-role-permission
```

- **L1 deterministic preflight**: sandbox four states × two themes; WCAG, hit areas, overflow, Hex/Emoji, CLS proxy; missing dependencies are SKIP.
- **L2 cold-context review**: inputs are proposal / design / specs / tasks / plan / MASTER / ui-spec / sandbox / rubric; blocking criterion is `P0 = 0` and `P1 = 0`; every finding needs evidence.
- **L3 human annotation**: only a human may set `ui-spec.md` line 3 to `> Review-Status: APPROVED`; after writing annotations back, reset it to PENDING and re-review.
- On convergence, write `review.md` with `ui-spec-sha256` / `sandbox-sha256` / `plan-sha256`; `apply` requires `scripts/onepress-review-lint.sh` to pass.
- Non-UI changes write `Result: SKIP` only; no ui-spec, sandbox or L1/L2/L3.

### Step 4 — Implement `/op-apply` (two stages)

| Stage | What | Output | Acceptance |
|-------|------|--------|------------|
| Stage 1 UI scaffold | Write the production view directly from `ui-spec.md` tokens (props-driven, four states) | Production component | Parity with `sandbox-preview.html` in Light + Dark |
| Stage 2 Schema wiring | Connect fields, error codes, permissions, submit logic | Real data flow | Structure and class lists unchanged |

There is no in-app State Bar: `sandbox-preview.html` is the single visual acceptance surface. **No DOM/RTL tests** — verify by eye, guard quality with the gate script.

### Step 5 — Collect evidence (verify-report)

Before verify, complete the `verify-report` artifact and run `bash scripts/onepress-evidence-lint.sh --change openspec/changes/<change>`: it requires fresh command output with exit codes, `Critical: 0`, `Important: 0`, and UI gate evidence when `ui-spec.md` exists. The code review must run in a cold context using `templates/code-reviewer.md` (subagent preferred, fresh human session as fallback).

### Step 6 — Verify `/op-verify`

Eight gates; any failure sends you back to the matching stage of `apply`:

| # | Gate | Mode |
|---|------|------|
| 0 | UI change ⇒ `ui-spec.md` + `sandbox-preview.html` present | AUTO |
| 1 | Four states match the matrix, CLS < 0.1 | MANUAL |
| 2 | Token purity (three regex scans) + WCAG contrast ≥4.5:1 (≥3:1 for large text/borders) | AUTO |
| 3 | Breakpoints: zero horizontal scroll, safe wrapping, `+n` disclosure | MANUAL |
| 4 | State-machine unit tests (pure logic only, RTL forbidden) | AUTO |
| 5 | A11y CRITICAL: focus ring, `aria-label`, `aria-describedby`, `aria-hidden` | AUTO |
| 6 | Touch targets ≥44×44px, `cursor-pointer`, 150–250ms, `motion-reduce:` | AUTO |
| 7 | Anti-patterns: zero Emoji icons, no blacklisted entries | AUTO |
| 8 | Sandbox parity: no visible drift vs `sandbox-preview.html` | MANUAL |

Run `bash scripts/onepress-gate.sh --change openspec/changes/<change>` to execute gates 0/0.5/2/4/5/6/7 automatically; the rest are printed as `MANUAL`. Before apply, complete the `review` artifact: `review.md` must exist with `Result: PASS`/`SKIP`, and `scripts/onepress-review-lint.sh` must pass; UI changes also require `Review-Status: APPROVED`.

After the plan artifact writes `plan.md`, run `bash scripts/onepress-plan-lint.sh --change openspec/changes/<change>`: fix every FAIL; in CI, `--strict` also fails on WARN.

Writes `openspec/changes/<change>/verify.md` with one of: `PASS` / `PASS WITH WARNINGS` / `FAIL`. CRITICAL issues block archiving.

### Step 7 — Archive `/op-archive`

```text
/op-archive
```

1. Delta specs sync into `openspec/specs/<capability>/spec.md` (main specs);
2. Components created or changed are **appended** to `docs/ui-components.md` (append rows only — never reorder or delete history);
3. The change directory moves to `openspec/changes/archive/YYYY-MM-DD-<change>/`;
4. `finalize.md` records the closeout.

> **OpenCode behaves like every other harness**: run `/op-archive` directly; append the component row afterwards if needed:
> `bash scripts/onepress-registry-append.sh --root . --name <Name> --path <path> --archetype <Archetype> --props '<signature>'`
> The script is idempotent and only appends to the chosen section.

Batch: `/op-bulk-archive`. Sync specs only: `/op-sync`.

---

## 4. Command reference

| Command | Qoder | OpenCode | Trae | Cursor | Purpose |
|---------|:-----:|:--------:|:----:|:------:|---------|
| `/op-new <name>` | ✅ | ✅ | ✅ | ✅ | Contract init (proposal + design + ui-spec + sandbox) |
| `/op-continue` | ✅ | ✅ | ✅ | ✅ | Produce the next artifact |
| `/op-ff` | ✅ | ✅ | ✅ | ✅ | Produce all remaining artifacts |
| `/op-propose` | ✅ | ✅ | ✅ | ✅ | Full proposal in one step |
| `/op-explore` | ✅ | ✅ | ✅ | ✅ | Discussion only, no files |
| `/op-update` | ✅ | ✅ | ✅ | ✅ | Revise planning artifacts (native, experimental) |
| `/op-apply` | ✅ | ✅ | ✅ | ✅ | Two-stage implementation |
| `/op-verify` | ✅ | ✅ | ✅ | ✅ | Eight gates |
| `/op-finish` | ✅ | ✅ | ✅ | ✅ | Combined closeout (verify-report → verify → finalize) |
| `/op-sync` | ✅ | ✅ | ✅ | ✅ | Sync delta specs only |
| `/op-archive` | ✅ | ✅ | ✅ | ✅ | Archive + registry append |
| `/op-bulk-archive` | ✅ | ✅ | ✅ | ✅ | Archive several changes |
| `/op-onboard` | ✅ | ✅ | ✅ | ✅ | Guided first-run walkthrough (native) |
| `/op-review` | ✅ | ✅ | ✅ | ✅ | Design review gate (L1/L2/L3) |

- **All four harnesses** ship the same 14 `commands/op-<key>.md` entry files (byte-identical across ends), each forwarding to exactly one fixed target.
- **Qoder / Trae / Cursor**: OpenSpec 2.0 installs all 12 skills into `.agents/skills/`; the installer mounts one `onepress-discipline` reference line after each `SKILL.md` frontmatter and ships two internal commands backing `/op-review` and `/op-finish`.
- **OpenCode**: shares the same `.agents/skills/`, ships the same 14 `/op-*` entries, and adds `commands/openspec-review-change.md` / `commands/openspec-finish-change.md` as internal forwarding targets:

```bash
openspec status --change <name> --json          # progress and next step
openspec instructions <artifact> --change <name> --json
openspec validate <name> --strict               # spec validation
openspec archive <name> --yes                   # archive and sync specs
```

---

## 5. Change naming convention

```text
{type}-{YYMMDD}-{NNN}-{slug}

Display layer (docs / commits / chat):  FEAT-261103-001-user-role-permission
Tool layer (directory name, lowercase): feat-261103-001-user-role-permission
```

- `type`: `feat` / `fixbug` / `refactor` / `perf` / `docs` / `chore` / `test` / `revert` — exactly one per change;
- `YYMMDD`: creation date; `NNN`: same-day counter starting at `001`;
- `slug`: 1–10 English words, kebab-case, describing the feature rather than a task list;
- OpenSpec forces lowercase kebab-case for directory names; uppercase is display-only;
- Archive prepends `YYYY-MM-DD-` automatically.

Full details: `studio/openspec/CHANGE_NAMING.md`.

---

## 6. Asset layering and upgrades

| Layer | Assets | Upgrade behavior |
|-------|--------|------------------|
| harness (maintained by onePress) | `commands/`, `skills/`, `opencode.json`, `openspec/schemas/onepress-v26/` | Full overwrite (delete then write) |
| project (owned by target repo) | `docs/ui-components.md`, `openspec/changes/` | Skip if exists (Protect Local), never overwritten |
| local modifications | Uncommitted harness edits in the target repo | Prompt and skip |

Upgrade = re-run the script (`.\install.ps1` / `./install.sh`) with the new pack; `onePress.lock`'s `version` decides "fresh install" vs "upgrade", and stale managed files from the older version are cleaned using the lock manifest. A missing or corrupt lock means fresh install — project-level assets stay protected.

Uninstall: remove everything except `protectedAssets` from `onePress.lock` (`.opencode/`, `.qoder/skills/onepress-discipline/`, `.trae/skills/onepress-discipline/`, `.trae/commands/openspec-review-change.md`, `.trae/commands/openspec-finish-change.md`, `.cursor/skills/onepress-discipline/`, `openspec/schemas/onepress-v26/`), keeping `docs/ui-components.md` and `openspec/changes/`; `.agents/skills/` belongs to the OpenSpec CLI and is left in place (run `openspec update` to drop the reference lines).

---

## 7. Template pack layout

```text
onePress/                    # release pack root (generated from studio/pack/)
├── README-ch.md            # Chinese README (default)
├── README.md               # English README (this file)
├── VERSION                 # Version (upgrade baseline)
├── manifest.json           # Single source of truth for asset counts and layers
├── install-plan.tsv        # Derived from manifest.json; sole write plan + lock.files source
├── ASSETS.md               # Asset manifest (layer + overwrite policy)
├── INSTALL_PROMPT.md       # AI install entry (five sections, script-equivalent fallback)
├── install.ps1             # Windows installer (detect/write/check/report in one command)
├── install.sh              # macOS / Linux installer
├── opencode/               # OpenCode harness assets (24 files)
│   ├── opencode.json
│   ├── agent/ux-architect.md
│   ├── commands/op-*.md    # 14 user entries (/op-<key>)
│   ├── commands/otest-*.md # 4 Otest entries
│   ├── commands/openspec-review-change.md
│   ├── commands/openspec-finish-change.md
│   ├── plugin/onepress-guard.ts  # four-carrier hook adapter (installed)
│   └── skills/superpowers-tdd/SKILL.md
├── qoder/                  # Qoder harness assets (23 files)
│   ├── skills/onepress-discipline/SKILL.md
│   ├── skills/testing-impl-story/SKILL.md
│   ├── commands/op-*.md    # 14 user entries
│   ├── commands/otest-*.md # 4 Otest entries
│   ├── commands/openspec-review-change.md
│   ├── commands/openspec-finish-change.md
│   └── settings.json       # PreToolUse / PostToolUse / Stop hard guard (installed)
├── trae/                   # Trae harness assets (22 files)
│   ├── skills/onepress-discipline/SKILL.md
│   ├── commands/op-*.md    # 14 user entries
│   ├── commands/otest-*.md # 4 Otest entries
│   ├── commands/openspec-review-change.md
│   ├── commands/openspec-finish-change.md
│   └── hooks.json          # PreToolUse / PostToolUse / Stop hard guard (installed)
├── cursor/                 # Cursor harness assets (28 files)
│   ├── skills/onepress-discipline/SKILL.md
│   ├── skills/onepress-otest/       # SKILL.md + 3 references
│   ├── skills/onepress-ui-shadcn/   # SKILL.md + references/tokens-and-a11y.md
│   ├── commands/op-*.md    # 14 user entries
│   ├── commands/otest-*.md # 4 Otest entries
│   ├── commands/openspec-review-change.md
│   ├── commands/openspec-finish-change.md
│   └── hooks.json          # beforeShellExecution / beforeMCPExecution / afterFileEdit / stop hard guard (installed)
├── scripts/                # Pack-side scripts
│   ├── onepress-gate.sh    # Gates 0/0.5/2/4/5/6/7 AUTO + MANUAL 1/3/8 (installed)
│   ├── onepress-plan-lint.sh  # plan + design + tasks structural lint (installed)
│   ├── onepress-design-lint.sh  # design.md §0-§6 contract + D-01..D-10 (installed)
│   ├── onepress-evidence-lint.sh  # verification-evidence lint (installed)
│   ├── onepress-review-lint.sh  # review.md receipt + contract hash lint (installed)
│   ├── onepress-verify.sh  # Evidence Map orchestration + --scope/--range/--churn (installed)
│   ├── onepress-postdeploy.sh  # post-deploy entry: run / register-defect / to-openspec / doctor (installed)
│   ├── onepress-telemetry.sh  # local JSONL telemetry (installed)
│   ├── onepress-telemetry.ps1  # Windows peer writer with spool fallback (installed)
│   ├── onepress-otest.mjs / .sh / .ps1  # Otest pipeline entry (installed)
│   ├── gen-carrier-assets.mjs  # carrier projection generator (installed)
│   ├── onepress-ui-lint.mjs  # UI token + static a11y lint (installed)
│   ├── onepress-hook-guard.mjs  # four-carrier hard guard, exit 2 on hard red lines (installed)
│   ├── onepress-skill-lint.mjs  # SKILL.md size lint (<20000 bytes, <500 lines) (installed)
│   ├── onepress-skills-prune.sh / .ps1  # pre-install skill prune (installed)
│   ├── sandbox-preflight.spec.ts  # L1 pre-flight (installed, optional deps)
│   └── onepress-registry-append.sh  # Append a component row (shipped, run manually)
├── .onepress/config.json   # unified runtime config, schemaVersion 2.6.0 (installed)
└── openspec-schema/onepress-v26/   # Schema installed into target repos (16 files, incl. templates/ui-spec.md + review.md + review-ledger.md + review-rubric.md + verification.md + code-reviewer.md)
```

> Tooling logical items count **26** (`.ps1` shares an item with its `.sh`; `onepress-registry-append.sh` is an assistant script; plus `onepress-hook-guard.mjs`, `onepress-skill-lint.mjs`, `.onepress/config.json`): `manifest.json` → `counts.tooling` is the single source of truth. `onepress-skills-prune.sh` and `onepress-skills-prune.ps1` install alongside the other tooling scripts and run before any asset is written; `onepress-postdeploy.sh` is the post-deploy verification entry (`run` / `register-defect` / `to-openspec` / `doctor`).

> `blueprint/` (iteration blueprints) and `openspec/` (this toolkit's own spec workspace) live in the **studio repo**, never in this release pack. The release pack is generated from `studio/pack/`.

---

## 8. FAQ

**Q: The agent cannot find `INSTALL_PROMPT.md` after cloning?**
A: Usually the sparse-checkout path does not match the real layout (cone mode silently checks out nothing, no error). Have it verify with `git ls-tree -r --name-only HEAD`, then fall back to `git sparse-checkout disable` (the pack is only KB-sized). This is already covered in the install block above, so it normally self-recovers.

**Q: `/op-continue` stops at the plan step saying `superpowers:writing-plans` is unavailable?**
A: Since 1.0.4 every Superpowers skill reference in onepress-v26 carries an inline fallback (brainstorm / plan / apply 2c / finalize), so a missing skill no longer halts the flow — the agent writes `plan.md` inline with Spec / Global Constraints / Review Focus / File Structure / Files / Interfaces / Self-Review. On older versions (schema version ≤ 4) just upgrade and re-install; after writing the plan run `bash scripts/onepress-plan-lint.sh --change <change>`.

**Q: The target repo has no OpenSpec?**
A: Install still completes, but `/openspec-*` skills and `ui-spec.md`/`sandbox-preview.html` generation require OpenSpec. Run `openspec init --tools qoder|trae|cursor|opencode` first.

**Q: Where are the workflow skills on OpenCode?**
A: OpenSpec 2.0 installs them into `.agents/skills/openspec-*`, shared by all four harnesses; this pack only adds `commands/openspec-review-change.md`. If they are missing, run `openspec init --tools opencode` or `openspec update`.

**Q: Can onePress design UI and interaction by itself?**
A: Yes, with a precise caveat: it is constraint-driven generation, not free-form art direction. Given a requirement plus `MASTER.md`, retrieval results and the component registry, it derives page archetypes, all 16 token channels (including dark mode), the four-state matrix, breakpoint rules, motion timing and an anti-pattern list, then emits a clickable `sandbox-preview.html` and the production component. It does not create logos, illustration or brand voice, does not replace human sign-off, and does not write DOM snapshot tests. Capability boundary: **§2.3**; the path: **§2.4**.

**Q: Can I install only one harness?**
A: Yes — that is the default. The installer detects by directory: `.qoder/` only → Qoder only, `.trae/` only → Trae only, `.cursor/` only → Cursor only, several present → every detected harness, none → it asks first. You can also pass `--harness trae,cursor`. To add another harness later, re-run the install; only that harness is written and the existing one is untouched.

**Q: Should `.qoder/`, `.opencode/`, `.trae/`, `.cursor/` be committed?**
A: No — they are local environment config. Do commit `onePress.lock` and `docs/ui-components.md`.

**Q: How do I confirm the install?**
A: Check the exit code and the report — `0` plus the closing line `onePress v<version> 安装完成（harnesses: <scope>）` means success; skipped items and check results are already listed. To double-check yourself, three spots — `onePress.lock` exists with the matching `version`; every `.qoder/commands/`, `.trae/commands/` and `.cursor/commands/` file has one `onepress-discipline` reference line; `openspec/schemas/onepress-v26/` has 16 files (incl. `templates/ui-spec.md` and `templates/review-rubric.md`).

**Q: Will a re-install clobber my edits to tooling files?**
A: No. Tracked files with uncommitted changes are reported and skipped; existing skill reference lines are skipped, and command bodies are never rewritten.

**Q: Will my existing `.qoder/` / `.trae/` / `.cursor/` be damaged?**
A: No. onePress only adds a skill file and inserts one reference line after the frontmatter; command bodies are untouched.

---

## License

MIT
