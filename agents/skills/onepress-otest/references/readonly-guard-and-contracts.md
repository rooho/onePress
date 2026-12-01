# Read-only guard and contracts

Use BrowserContext routing with `serviceWorkers: 'block'`.

- Allow `GET`, `HEAD`, and `OPTIONS` by default.
- Allow non-safe methods only through an explicit read-only path allowlist.
- GraphQL: parse JSON and allow only explicit `query` or anonymous query blocks. Block `mutation`, `subscription`, mixed batches, non-JSON, persisted writes, and parse failures.
- tRPC: distinguish queries from mutations; POST writes are blocked by default.
- Record only method, path, protocol, rule, and count for blocked requests.

Core interfaces use consumer-side Zod 4 `safeParse()`. Shape validity is not proof of business correctness or tenant authorization. OpenAPI/AJV checks are supplementary.
