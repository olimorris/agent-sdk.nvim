---
date: 2026-11-16
topics: ["adapters", "scope"]
paths: ["lua/agentsdk/adapters/**", "lua/agentsdk/extensions/**", "doc/configure/**"]
amends: [12]
superseded_by: [26]
amended_by: [22]
---
# The SDK ships one adapter per API format

The SDK ships an adapter only for an API format that needs its own code. Over HTTP that's OpenAI, OpenAI Responses, Anthropic, Gemini and Copilot. Every other provider, like Ollama or OpenRouter, extends one of them, either in the user's config or in its own plugin. Pull requests that add a vendor adapter are declined, and point to extending instead.

Without this, the repo becomes an adapter registry, and its upkeep grows with every provider. The work goes into making the base adapters extensible instead: an extension can override any handler, not only the URL, key and model. OpenRouter is the test of that. Its session IDs, routing and provider preferences must all be reachable by extending `openai`, with no change to the SDK.

This replaces the second paragraph of [0012](0012-adapters-start-from-codecompanion.md), including OpenRouter as a built-in exception.

## Considered options

- **Ship an adapter per vendor:** rejected. Most vendors differ from a base format only in their URL and a few fields, and every one would be another adapter to keep current
- **OpenRouter as a built-in exception:** rejected. If extending can't cover OpenRouter, the base adapter isn't extensible enough, and that's the thing to fix

## Consequences

- The docs show how to extend an adapter, including overriding handlers, with Ollama and OpenRouter as examples
- An adapter for a popular provider can live in its own plugin, and later in an AgentSDK organisation, without a pull request to this repo
- ACP agents follow the same rule, from one `acp` adapter. See [0017](../0017-one-acp-adapter.md)

## Amendment: The SDK ships extensions

The SDK may ship an extension built with `extend()` for a vendor that needs built-in support. These live under `agentsdk.extensions.*`. GitHub Copilot is the first, as `agentsdk.extensions.copilot`, an extension of `openai`, so the adapter list in the first paragraph is out of date: Copilot is an extension, not an adapter. OpenRouter may follow.

The rule against vendor adapters still holds. A shipped extension uses only what `extend()` exposes, like any extension in a user's config or another plugin. If it can't reach something it needs, the fix is to make the base adapter more extensible, as this ADR already says.
