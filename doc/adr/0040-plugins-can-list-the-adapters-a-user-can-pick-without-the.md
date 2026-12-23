---
date: 2026-12-23
topics: ["adapters"]
paths: ["lua/agentsdk/adapters/init.lua", "lua/agentsdk/plugin.lua"]
---

# Plugins can list the adapters a user can pick, without the broken ones

## Context

A plugin that offers a menu of adapters, or completes their names on the command line, needs to know which ones there are. `sdk.adapter(name)` only finds a name the plugin already knows. A plugin can't work the list out itself, as the user's config is private to the SDK and [some adapters need no setup](0039-some-adapters-need-no-setup-and-the-users-config-wins.md).

## Decision

- `sdk.adapters()` takes no arguments and returns a list of plain tables, each with `name`, `formatted_name`, `type` and `source`
- `source` is `"user"` for an adapter from `setup()` and `"sdk"` for one that needs no setup. The user's come first, and each group is sorted by `name`
- A name the user has set up is listed once, as theirs
- A user's adapter shows the `formatted_name` in its own table, or else its `name`. The `base` never supplies it
- An adapter is on the list only if `sdk.adapter(name)` returns it and its `type` is `"http"` or `"acp"`. A broken one is left out, even when it reuses an SDK name. `sdk.adapter(name)` still gives its error
- Listing resolves adapters but never connects them, so it starts no agent, sends no request and reads no credentials

## Alternatives rejected

- **List a broken adapter with its error:** the user couldn't pick it, so every plugin would have to filter it out, and one that forgot would offer an adapter that can't work
- **Raise or return an error when one is broken:** a mistake in one adapter would empty the menu in every plugin
- **Return the adapters themselves:** each is a deep copy with every model and handler, and a menu needs four fields. Its `formatted_name` can also be the base's
- **Inherit `formatted_name` from the `base`:** a DeepSeek adapter with `base = "openai"` would show as "OpenAI", beside the real one
- **Call the SDK's adapters "built-in":** Copilot is an extension, not a built-in adapter
- **Check credentials and list only what works:** it could run a password manager or send a request each time a menu opens

## Consequences

- A listed adapter can still fail on its first prompt, such as when its key is missing
- A user whose adapter is missing from a menu isn't told why. Asking for it by name gives the error
- `anthropic = { base = "anthropic" }` shows as `anthropic`, not "Anthropic", until the user sets `formatted_name`
- A new adapter that needs no setup is listed with no other change, so it must have its own `formatted_name`
