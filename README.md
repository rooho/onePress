# onePress

> An OpenSpec × Superpowers × Tailwind/shadcn bridge toolkit — install a **complete frontend workflow** into any repository with a single prompt.

onePress V2.6.1 targets teams with **no dedicated designer**, where developers drive the work. It delivers four things:

1. **A spec-driven workflow** — OpenSpec 2.x owns *what to build and when*; Superpowers owns *how to write the code correctly*; onePress owns *how it looks and the quality floor*.
2. **A deterministic quality chain** — four Otest commands (`/otest-init`, `/otest-run`, `/otest-triage`, `/otest-defect`) backed by a zero-dependency Node 22+ kernel, plus the `onepress-ui-shadcn` token and a11y baseline.
3. **A four-carrier projection** — one source of truth for skills and commands, projected to Cursor, Trae, Qoder and OpenCode.
4. **Local-only telemetry** — JSONL events under `~/.onepress/telemetry/`, zero network access, privacy-first opt-out. Since 2.6.1 `report --format json` exposes live events only: `sources`, `m2_metrics`, `replay_baseline` and `--live-only` are removed, and no historical replay is read.

Zero runtime dependencies — any model with file read/write access can install it.

---

## Prerequisites

| Item | Requirement |
|------|-------------|
| Target repo | git initialized |
| OpenSpec CLI | `npm install -g @fission-ai/openspec@latest` (**>= 2.0.0**; on 1.x use onePress v1.1.0 instead) |
| AI assistant | Cursor / Trae / Qoder / OpenCode |
| Otest runtime | Node.js 22.12+; Playwright 1.65+ for isolated-retry acceptance |

---

## 1. Install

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
```
```bash
./install.sh --harness qoder --target ~/repo --dry-run --source ~/pack
```

The installer detects the carriers present in the target repo and installs only those. With none present it asks first and **never installs all by default**. `onePress.lock` records the actual scope; upgrades only overwrite enabled carriers.

### What gets installed

| Target path | Contents | Layer | Installed when |
|-------------|----------|-------|----------------|
| `AGENTS.md` / `CLAUDE.md` | Shared agent guidelines; `CLAUDE.md` is a projection of `AGENTS.md` | harness | always |
| `.agents/skills/onepress-{otest,ui-shadcn}/` | Shared Otest playbooks and Tailwind v4 × shadcn/ui v4 tokens + a11y reference | harness | always |
| `{cursor,trae,qoder,opencode}/commands/otest-*.md` | Four thin Otest command projections per carrier | harness | carrier selected |
| `{cursor,trae,qoder,opencode}/hooks.json`, `settings.json`, `opencode.json` | Carrier hard-guard configuration | harness | carrier selected |
| `cursor/skills/onepress-{otest,ui-shadcn}/` | Cursor skill projection (fallback when shared skills are not discoverable) | harness | Cursor selected |
| `openspec/schemas/onepress-v26/` | `schema.yaml` + 7 templates (8 files: `schema.yaml` + templates) | harness | always |
| `scripts/onepress-otest.{mjs,sh,ps1}` | Otest kernel and cross-platform thin wrappers | tooling | always |
| `scripts/onepress-*.mjs`, `scripts/onepress-telemetry.*`, `scripts/sandbox-preflight.spec.ts` | UI lint, skill lint, hook guard, telemetry, L1 preflight | tooling | always |
| `otest/templates/**` | Otest config, Playwright config, contracts and seed/smoke/a11y templates | tooling | always |
| `.onepress/config.json` | Unified runtime config, `schemaVersion` 2.6.0 | tooling | always |
| `.onepress/config.schema.json` | JSON Schema for the config (`$schema` target) | tooling | always |
| `docs/ui-components.md` | Component registry template | project | always (protect local) |
| `onePress.lock` | Version, install scope, managed files | harness | always |

The full write plan is derived from `pack/install-plan.tsv`; `pack/manifest.json` is the single source of truth for counts. `install-plan.tsv` has one row per `layer<TAB>source<TAB>target`.

> **2.6.x compatibility note**: `.onepress/config.json` is the governance/runtime contract (`schemaVersion` 2.6.0). Otest execution settings are still materialized by `otest init` into `.onepress/otest/otest.config.json` (also `schemaVersion` 2.6.0). Merging both into a single file is explicitly deferred to 2.7; until then both files ship and MUST stay version-aligned.

### Install scope is detected automatically

| Detection | What gets installed |
|-----------|---------------------|
| only `.qoder/` | Qoder assets only |
| only `.opencode/` | OpenCode assets only |
| only `.trae/` | Trae assets only |
| only `.cursor/` | Cursor assets only |
| several present | every detected carrier |
| none present | asks which to use — never installs all by default |

The unselected carrier gets no directory created and no files written. `onePress.lock`'s `harnesses` records the actual scope (`false` for the one not installed).

---

## 2. Four carriers, one projection

onePress V2.6.1 ships **four** carriers. `CLAUDE.md` is a Claude Code projection entry, not a separate carrier.

| Carrier | Directory | Commands |
|---------|-----------|----------|
| Cursor | `.cursor/` | `/otest-init`, `/otest-run`, `/otest-triage`, `/otest-defect` |
| Trae | `.trae/` | same four |
| Qoder | `.qoder/` | same four |
| OpenCode | `.opencode/` | same four |

Every carrier receives byte-identical `otest-*.md` projections generated from the shared SSOT. The retired `op-*`, `openspec-review-change`, `openspec-finish-change` and old workflow skills are not shipped and are removed on install.

---

## 3. Three-plane routing

| Plane | Owner | Entry points |
|-------|-------|--------------|
| What to build, when | OpenSpec 2.x | `/openspec`, `/openspec-propose`, `/openspec-apply-change`, `/openspec-verify-change`, `/openspec-archive-change` |
| How to write it correctly | Superpowers | `brainstorming`, `writing-plans`, `test-driven-development`, `using-git-worktrees`, `subagent-driven-development` |
| How it looks, quality floor | Tailwind v4 × shadcn/ui v4 + onePress | `onepress-ui-shadcn`, `onepress-ui-lint.mjs`, Otest four lanes |

Change artifacts live only under `openspec/changes/<id>/`. Never write planning docs into `docs/superpowers/`.

---

## 4. Tooling inventory

Tooling logical items: **20** (a `.ps1` shares an item with its `.sh`; 22 files on disk). `manifest.json` → `counts.tooling` is the single source of truth.

| Item | Purpose |
|------|---------|
| `scripts/onepress-otest.mjs` | Zero-dependency Otest kernel |
| `scripts/onepress-otest.sh` | POSIX thin wrapper |
| `scripts/onepress-otest.ps1` | Windows thin wrapper |
| `scripts/gen-carrier-assets.mjs` | Project the shared SSOT into four carriers |
| `scripts/onepress-ui-lint.mjs` | Semantic-token and static a11y lint |
| `scripts/onepress-hook-guard.mjs` | Four-carrier hard guard; exit 2 on red lines |
| `scripts/onepress-skill-lint.mjs` | `SKILL.md` size floor (< 20,000 bytes, < 500 lines) |
| `scripts/onepress-telemetry.mjs` | Local JSONL telemetry core |
| `scripts/onepress-telemetry.sh` | POSIX parameter-forwarding shim |
| `scripts/onepress-telemetry.ps1` | Windows parameter-forwarding shim |
| `scripts/sandbox-preflight.spec.ts` | Optional L1 preflight |
| `otest/templates/otest.config.json` | Otest runtime config |
| `otest/templates/gitignore` | Otest gitignore fragment |
| `otest/templates/playwright.config.ts` | Playwright configuration |
| `otest/templates/contracts/example.contract.ts` | Contract example |
| `otest/templates/tests/otest/fixtures.ts` | Shared test fixtures |
| `otest/templates/tests/otest/guard.spec.ts` | Read-only guard spec |
| `otest/templates/tests/otest/seed.spec.ts` | Seed spec |
| `otest/templates/tests/otest/smoke/smoke.spec.ts` | Smoke spec |
| `otest/templates/tests/otest/a11y/smoke.spec.ts` | Light/dark WCAG 2.2 AA spec |
| `.onepress/config.json` | Unified runtime config |

The OpenSpec schema installs **8 files** (`onepress-v26/schema.yaml` + 7 templates).

---

## 5. UI samples (shipped, not installed)

`pack/ui/` contains minimal reference implementations used when a target repo needs a starting point:

| Path | Purpose |
|------|---------|
| `pack/ui/react/` (`components.json`, `registry.json`, `app/globals.css`, `app/page.tsx`, `components/status-card.tsx`) | React sample with CSS-first OKLCH tokens and Idle / Loading / Empty / Error states |
| `pack/ui/vue/` (`components.json`, `registry.json`, `src/style.css`, `src/App.vue`, `src/components/StatusCard.vue`) | Vue sample with CSS-first OKLCH tokens and Reka UI-compatible semantics |

Both samples use only semantic Tailwind tokens, OKLCH CSS variables, accessible icon buttons and labelled form controls. They are copied manually; the installer does not write them.

---

## 6. Verification

```bash
openspec validate --all --strict
node scripts/onepress-ui-lint.mjs --root .
node scripts/onepress-skill-lint.mjs
```

Otest regression: `/otest-init` → `/otest-run` → `/otest-triage` → `/otest-defect`. Every completion claim must cite fresh command output and exit codes.

For the release pack itself:

```bash
bash dev/scripts/verify-manifest.sh
bash dev/scripts/verify-carriers.sh
bash dev/scripts/verify-installer-config.sh
bash dev/scripts/run-all-verifications.sh --jobs 4
```

---

## 7. Asset layering and upgrades

| Layer | Assets | Upgrade behavior |
|-------|--------|------------------|
| harness | `AGENTS.md`, `CLAUDE.md`, `agents/`, carrier skills/commands/config, `openspec/schemas/onepress-v26/` | Full overwrite (delete then write) |
| tooling | `scripts/`, `otest/templates/`, `.onepress/config.json` | Full overwrite |
| project | `docs/ui-components.md`, `openspec/changes/` | Protect local; never overwritten |

Upgrade = re-run the installer with the new pack. `onePress.lock`'s `version` decides fresh install vs upgrade; stale managed files are cleaned using the lock manifest. A missing or corrupt lock means fresh install — project-level assets stay protected.

---

## 8. Template pack layout

```text
onePress/                    # release pack root (generated from studio/pack/)
├── README-ch.md            # Chinese README (default)
├── README.md               # English README (this file)
├── AGENTS.md               # Shared agent guidelines (installed to repo root)
├── CLAUDE.md               # Claude Code projection (installed to repo root)
├── VERSION                 # Version (upgrade baseline)
├── manifest.json           # Single source of truth for asset counts and layers
├── install-plan.tsv        # Derived from manifest.json; sole write plan + lock.files source
├── ASSETS.md               # Asset manifest (layer + overwrite policy)
├── INSTALL_PROMPT.md       # AI install entry (script-equivalent fallback)
├── install.ps1             # Windows installer
├── install.sh              # macOS / Linux installer
├── shared/commands/        # Otest command SSOT (projected, not installed)
├── agents/skills/          # Shared onePress skills
├── {cursor,trae,qoder,opencode}/  # Four carrier projections
├── ui/react/               # React reference sample (shipped, not installed)
├── ui/vue/                 # Vue reference sample (shipped, not installed)
├── scripts/                # Pack-side tooling
├── otest/templates/        # Otest templates
├── .onepress/config.json   # Unified runtime config
└── openspec-schema/onepress-v26/  # Schema installed into targets (8 files)
```

`blueprint/` and the studio's own `openspec/` workspace live in the **studio repo**, never in this release pack.

---

## License

MIT
