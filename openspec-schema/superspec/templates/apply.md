# Apply Receipt

> Generated at the end of the apply phase to mark code-implementation
> complete and provide verify with the state it needs.
> Overwritten on each apply iteration; the repair-round counter grows.
> Cross-round history lives in `review-ledger.md` — this file only keeps
> the current iteration plus a pointer.

**Change**: `<change-name>`
**Iteration**: `1` (repair round, taken from `review-ledger.md`)
**Ledger**: `review-ledger.md`
**Applied at**: `YYYY-MM-DD HH:mm`
**Executor**: `subagent-driven-development` | `executing-plans` | `inline-2c`

---

## Workspace

- **Worktree**: `.worktrees/<change-name>/` (or `single-workspace`)
- **Branch**: `<branch-name>`

---

## Commits

- **Range**: `<from-sha>..<to-sha>` (or `none` if nothing committed yet)
- **Count**: `<n>`

---

## Tasks

- **Completed**: `X of Y` checkboxes in tasks.md flipped to `- [x]`
- **Remaining**: `<list ids of unfinished tasks, or "none">`

---

## TDD Evidence

> Paste real output only. No speculative wording. This table is the single
> authoritative statistics area: when it exists, legacy `- [x] N.N` blocks
> are ignored. `Status` must be `PASS`, `FAIL`, or `N/A`; `PASS` needs
> explicit RED and GREEN evidence, `N/A` needs a reason.

| Task | Status | RED | GREEN |
|---|---|---|---|
| `<task id>` | `PASS` | `<failing test name; exit code>` | `<passing command; exit code>` |
| `<task id>` | `N/A` | `<reason: docs/config only>` | `—` |

**TDD exceptions** (optional, docs/config-only tasks):

- `<task id>`: `TDD: N/A (<reason>)`

If a GREEN claim has no matching RED run, record here that the ghost code
was deleted and the task returned to RED.

---

## Root-Cause Log

> Current iteration only. Append every diagnosis to `review-ledger.md`
> (`Action: root-cause`); do not carry previous iterations here.
> When the same `Fingerprint` appears a second time, mark the ledger row
> `Action: rewrite` with `FORCE-REWRITE`, rewrite the module, and add its
> `## Boundary Matrix` instead of another local patch.

| # | Trigger | Earliest cause / data source | Hypothesis | Experiment | Outcome |
|---|---|---|---|---|---|
| 1 | `<failing test or error>` | `<file:line>` | `I think X is the root cause because Y` | `<smallest change>` | `confirmed / disproved (reverted)` |

Write `None` when no unexpected failure occurred in this iteration.

---

## Task Evidence

```text
$ <command for the last completed task>
...
exit code: <0>
```

```text
$ <test / build / lint command>
...
exit code: <0>
```

---

## Spec Drift

- `<requirement id>` → `<task id>` (or `None`)

---

## Next step

`<e.g., "Run the verify-report artifact" or "Re-run apply to address <issue>">`
