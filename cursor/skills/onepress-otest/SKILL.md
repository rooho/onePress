---
name: onepress-otest
description: Use when running, triaging, or drafting defects from deployed-environment Otest checks. Triggers include /otest-init, /otest-run, /otest-triage, and /otest-defect.
metadata:
  onepress-version: "2.6.1"
---

# onePress Otest

Otest is the deterministic post-deploy verification chain. Route only to the requested command; never invent extra stages.

## Command router

- `/otest-init` — probe Node/Playwright and scaffold config, contracts, tests, and ignore rules.
- `/otest-run` — execute Lane 0 read-only guard and Lane 1 Playwright; Lane 1 is the only blocking lane.
- `/otest-triage` — build a bounded Trace failure packet; escalate to MCP only with an explicit flag.
- `/otest-defect` — deduplicate a confirmed non-Flaky P1+ failure into an OpenSpec draft for human approval.

## Safety red lines

- Production is read-only by default. Block any request that cannot be proven read-only.
- Never write credentials, Cookie, Authorization, Prompt, page bodies, request bodies, or response bodies to evidence.
- Never weaken assertions, add `test.skip`/`test.fixme`, modify business code, commit, push, or close a defect automatically.
- A Flaky test never creates a defect draft.
- Missing Node 22+, Playwright, browsers, tests, or valid config is `DEGRADED` (exit 2), never PASS.

## References

- `references/readonly-guard-and-contracts.md`
- `references/lane2-trace-cli-playbook.md`
- `references/lane3-mcp-security-and-webmcp.md`
