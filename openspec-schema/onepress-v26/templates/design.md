## 0. Immutable Implementation Guardrails

<!-- At least two verifiable guardrails. Use MUST NOT. These are checked
by the change's verification evidence and may not be renegotiated during
implementation. -->

- MUST NOT add a cache, memoization layer, or background prefetch that
  this document does not declare in §3.
- MUST NOT introduce a new abstraction layer (adapter, factory,
  registry, wrapper) that no contract in §3 requires.
- MUST NOT leave `TODO` / `TBD` / legacy optimization placeholders in
  shipped code paths; either implement the behavior or delete the hook.
- MUST NOT expand scope beyond §1 Goals without an approved change.

## 1. Context & Non-Goals

<!-- Background, current state, constraints, stakeholders. Cite the
proposal's Why and the relevant specs. -->

**Goals:**

<!-- What this design achieves. 2-4 bullets. -->

**Non-Goals:**

<!-- 3-5 explicit YAGNI boundaries. Fewer than 3 or more than 5 is a
contract violation. Each bullet names something this change will NOT do. -->

1. <!-- non-goal -->
2. <!-- non-goal -->
3. <!-- non-goal -->

## 2. System Invariants

<!-- Numbered invariants (INV-01, INV-02, ...) that must hold before and
after the change. Tasks reference them as INV-xx. -->

## 3. Interface & Data Contracts

<!-- Public signatures, request/response shapes, file formats, schema
fields, ownership. State what is frozen and what may evolve. -->

## 4. Failure Modes & Degradation

<!-- A table: failure mode | detection | user-visible behavior | recovery.
At least three rows. -->

| Failure mode | Detection | User-visible behavior | Recovery |
|---|---|---|---|
| <!-- failure --> | <!-- detection --> | <!-- behavior --> | <!-- recovery --> |

## 5. Rejected Alternatives & Trade-offs

<!-- One ADR per non-trivial decision. Keep rejected alternatives visible
so the implementer does not re-litigate settled choices without new
evidence. -->

### ADR-001: <!-- decision title -->

- **Context**: <!-- forces at play -->
- **Decision**: <!-- what was chosen -->
- **Alternatives considered**: <!-- what was rejected and why -->
- **Rationale**: <!-- why this option wins -->
- **Consequences**: <!-- what becomes easier / harder -->

### Risks / Trade-offs

| Risk | Mitigation |
|---|---|
| <!-- risk --> | <!-- mitigation --> |

## 6. Rollback, Migration & Observability

<!-- Rollback steps, data/config migration and compatibility window, and
the signals (logs / metrics / telemetry) that prove the change is
healthy. Optional for standard changes; required for strict. -->
