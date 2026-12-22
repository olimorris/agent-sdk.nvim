---
date: 2026-12-22
topics: ["sessions", "adapters"]
paths: ["lua/agentsdk/init.lua", "lua/agentsdk/session.lua", "lua/agentsdk/test.lua", "scripts/lint.lua", "doc/configure/custom-adapters.mdx"]
---

# Public functions take one opts table

## Context

`session:prompt(content, opts)`, `session:ask(content, opts)`, `connect(adapter, opts)` and `connection:request(request, emit)` fixed their params by position. Adding, removing or reordering one would break every plugin or custom adapter that uses it.

## Decision

- A function that a plugin or custom adapter calls or supplies takes one param. When it needs more than one value, that param is an `opts` table
- A function with a single value, like `sdk.adapter(name)`, keeps it as it is
- Adapter handlers keep `(self, args)`, as `args` is already a table
- Internal functions can take several params. Many are ports of CodeCompanion's ([0027](0027-transports-and-adapters-port-codecompanion.md)), and nothing outside the SDK calls them
- `make lint` checks this, and CI runs it

## Alternatives rejected

- **Accept a string as well, as in `session:prompt("Hello")`:** it's shorter, but leaves two ways to call the same function
- **Give internal functions an `opts` table too:** it moves them further from CodeCompanion's, and they can change without breaking anyone

## Consequences

- A new option never changes a function's signature
- The shortest prompt is longer: `session:prompt({ content = "Hello" })`. Passing a string raises an error that shows the new form
- A custom adapter written for the old `connect` and `request` must be updated
