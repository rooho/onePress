# Verification Evidence — `<change-name>`

> Live evidence recorded before `verify`. Every command MUST have been
> executed after the latest code change. Do not paste output from the apply
> session or an earlier iteration. No speculative wording.

**Change**: `<change-name>`
**Iteration**: `<integer; copy from apply.md>`
**BASE_SHA**: `<sha or "uncommitted: <branch-point>">`
**HEAD_SHA**: `<sha or "working-tree">`
**Captured at**: `YYYY-MM-DD HH:mm`
**Environment**: `<OS / runtime / package manager versions>`
**Validation Level**: `strict | downgraded (<reason; config.yaml declares it>)`

---

## 1. Commands

> The Gate Function: every completion claim maps to a command that can
> prove or disprove it. A claim with no command is `unverified`.

| # | Claim to prove | Command | Required? |
|---|---|---|---|
| 1 | `<claim>` | `<exact command>` | `yes` |

---

## 2. Fresh Command Results

> Paste raw terminal excerpts. Keep the exit code line for every command.
> Long logs may be trimmed to the head and tail, but the pass/fail counts
> and the final exit code MUST remain visible.
>
> Summary only: a result block MUST stay within 40 lines and MUST contain a
> `log: <path>` line pointing at the full output. Full logs belong in
> `temp/logs/<label>.log`, never inline in this report.

### 2.1 `<command label>`

```text
$ <exact command>
...
<pass/fail counts or build result>
exit code: <0>
```

### 2.2 `<command label>`

```text
$ <exact command>
...
exit code: <0>
```

### 2.3 UI checks (only when `ui-spec.md` exists)

```text
$ node scripts/onepress-ui-lint.mjs --root .
...
exit code: <0>
```

```text
$ npx playwright test tests/otest/a11y
...
exit code: <0>
```

If no runnable UI target exists, record `SKIP: <reason>` here instead of a
passing exit code.

---

## 3. Evidence Table

| # | Command | Exit code | Pass / fail counts | Run at | Fresh? |
|---|---|---|---|---|---|
| 1 | `<command>` | `0` | `<34/34 pass>` | `YYYY-MM-DD HH:mm` | `yes` |

**Unverified claims** (no command could prove them):

- `<claim>` — `<why it cannot be verified>` (or `None`)

**Warnings / exclusions**:

- `<warning>` — `<explicit exclusion rule>` (or `None`)

---

## 4. Spec Coverage and Task Completion

| Requirement | Task(s) | Evidence row(s) | Status |
|---|---|---|---|
| `<requirement header>` | `<task id>` | `<#>` | `covered / gap` |

- **Tasks**: `X of Y` complete
- **Spec drift**: `<none / list>`

---

## Overall Decision

- [ ] ✅ PASS — all required commands exit 0, tasks complete, spec gaps none
- [ ] ❌ FAIL — `<blocking finding or failing command>`

**Next step**:

`<run verify / return to apply and fix <id>, then re-run this evidence>`
