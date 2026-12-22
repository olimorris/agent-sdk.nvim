---
date: 2026-12-22
topics: ["sessions", "adapters"]
paths: ["lua/agentsdk/**", "scripts/lint.lua", "doc/configure/custom-adapters.mdx"]
---

# Module functions take one opts table

## Context

`session:prompt(content, opts)`, `session:ask(content, opts)`, `connect(adapter, opts)` and `connection:request(request, emit)` fixed their params by position. Adding, removing or reordering one would break every plugin or custom adapter that uses it.

Functions inside the SDK had the same problem on a smaller scale. `models.get(base, headers, token)` takes three values that are easy to pass in the wrong order, and nothing in `M.get` says whether plugins may call it.

## Decision

- A function on a module or class takes one param. When it needs more than one value, that param is an `opts` table. This covers what plugins and custom adapters call or supply, and the SDK's own modules
- A function with a single value, like `sdk.adapter(name)`, keeps it as it is
- Adapter handlers keep `(self, args)`, as `args` is already a table
- A `local` function can take several params, as only its own file calls it
- `make lint` checks this, and CI runs it

## Alternatives rejected

- **Accept a string as well, as in `session:prompt("Hello")`:** it's shorter, but leaves two ways to call the same function
- **Limit it to what plugins and custom adapters call:** a reader can't tell those from the rest, and the lint would need a list of them

## Consequences

- A new option never changes a function's signature
- The shortest prompt is longer: `session:prompt({ content = "Hello" })`. Passing a string raises an error that shows the new form
- A custom adapter written for the old `connect` and `request` must be updated
- Module functions no longer match the signatures of the CodeCompanion functions they're ported from ([0027](0027-transports-and-adapters-port-codecompanion.md)), so a fix carried across needs its calls changed
