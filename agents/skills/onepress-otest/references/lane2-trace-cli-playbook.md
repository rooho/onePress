# Lane 2 Trace and CLI playbook

Lane 2 starts only after a non-Flaky Lane 1 failure.

1. Validate that the Trace is a real ZIP archive.
2. Run the Playwright Trace terminal parser.
3. Extract actions, requests, console entries, errors, and the failed snapshot phase.
4. Write a bounded `failure-packet.json` under 3k estimated tokens.
5. Redact credentials, cookies, authorization headers, page text, and payload bodies.
6. If needed, use the Playwright CLI for no more than 10 targeted reproduction steps.

Do not start MCP from Lane 2. Stop and ask for explicit escalation when the failure remains unexplained.
