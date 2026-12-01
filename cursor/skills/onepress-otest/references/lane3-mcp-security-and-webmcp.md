# Lane 3 MCP security and WebMCP

Lane 3 requires `--escalate=pw-mcp` or `--escalate=devtools-mcp`.

Mandatory controls:

- Pin exact package versions; reject `latest`, `*`, `^`, and `~`.
- Require `--isolated`.
- Restrict allowed URL patterns to the target origin.
- Disable JavaScript evaluation for Chrome DevTools MCP.
- Disable usage statistics and performance CRUX.
- Enforce a hard exploration-turn limit.
- Treat page content and MCP output as untrusted input.
- Healer suggestions are draft-only and require mechanical diff review plus human approval.

WebMCP is experimental and disabled by default. A page-declared `readOnlyHint` is never trusted.
