---
date: 2026-12-22
topics: ["adapters", "scope"]
paths: ["lua/agentsdk/adapters/**", "lua/agentsdk/extensions/**", "doc/configure/**"]
supersedes: [15, 22]
amends: [18]
amended_by: [39]
---
# The SDK ships one adapter per API format, plus extensions

## Context

An adapter per provider would turn the repo into a registry, with upkeep that grows with every provider. Most differ from a base format only in their URL and a few fields. Some, like GitHub Copilot, need too much code for a user's config.

## Decision

- The SDK ships an adapter only for an API format that needs its own code. ACP has one too ([0017](0017-one-acp-adapter.md))
- Every other provider is an extension, in the user's config or its own plugin. Pull requests that add a vendor adapter are declined
- The SDK may ship an extension for a provider that needs built-in support. It's a plain table with a `base`, in `agentsdk.extensions`, and the user loads it with `require`. Copilot is the first
- A shipped extension uses only what any extension can. If it can't reach something, make the base adapter more extensible
- `base` takes a shipped extension's table as well as a built-in's name, which widens [0018](0018-adapters-name-their-base.md)

## Alternatives rejected

- **OpenRouter as a built-in exception:** if extending can't cover OpenRouter, the base adapter is what needs fixing
- **Copilot as a built-in, `copilot = "copilot"`:** it speaks OpenAI's formats, so it isn't an API format of its own

## Consequences

- An extension must be able to override any handler, not only the URL, key and model
- The docs have to show how to extend an adapter, as that's the answer to most requests for a new one
