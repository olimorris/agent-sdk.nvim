---
date: 2026-12-23
topics: ["adapters"]
paths: ["lua/agentsdk/adapters/init.lua", "lua/agentsdk/extensions/copilot.lua"]
amends: [2, 26]
---

# Some adapters need no setup, and the user's config wins

## Context

Every adapter had to be in `agentsdk.setup()` before a plugin could use it ([0002](0002-users-configure-adapters-once.md)), even when the config changed nothing. A user with a Copilot login, or an API key in the usual environment variable, had to write `copilot = require("agentsdk.extensions.copilot")` or `openai = "openai"` before they could chat. CodeCompanion's users have never had to, so it can't move to the SDK until these names work without config.

## Decision

- `sdk.adapter(name)` looks in the user's config first, then in the SDK's own list: `anthropic`, `copilot`, `gemini`, `openai` and `openai_responses`
- The user's config for a name replaces the SDK's adapter. Nothing is merged from it unless the config names it as its `base`. An invalid config returns its error, and never falls back to the SDK's adapter
- The list is written out in `lua/agentsdk/adapters/init.lua`. A name is never turned into a module to load, as that would let in `acp` and internal files
- `acp` isn't on the list. It has no agent of its own, so without a command from the user there's nothing to start
- Plugins still can't register adapters. They get a copy, as before, and can change it

This changes 0002, where every name came from the user's config. It also changes the line in [0026](0026-one-adapter-per-api-format-plus-extensions.md) that says the user loads a shipped extension with `require`. That's now only needed to extend Copilot, which is still an extension and not a built-in adapter.

## Alternatives rejected

- **Let plugins register adapters:** two plugins could still register different adapters under one name, which is why 0002 ruled it out
- **Fill in the SDK's adapters in `setup()`:** a user who never calls `setup()` would get none
- **Fall back to the SDK's adapter when the user's config is invalid:** requests could go to another URL, or use another key, without the user knowing
- **Include `acp` and let it fail when it connects:** the plugin would show an adapter that can never work, and the error would arrive on the first prompt instead of when it's looked up

## Consequences

- A name can resolve without its credential. A missing key or login shows up on the first prompt, not from `sdk.adapter()`
- The five names are part of the API, so removing one or changing what it means is a breaking change
- A new API format's adapter has to be added to the list, or it needs config
