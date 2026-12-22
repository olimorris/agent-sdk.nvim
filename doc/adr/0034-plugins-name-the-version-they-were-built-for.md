---
date: 2026-12-22
topics: ["scope", "versioning"]
paths: ["lua/agentsdk/init.lua", "lua/agentsdk/plugin.lua", "lua/agentsdk/version.lua", "release-please-config.json"]
---

# Plugins name the version they were built for

## Context

Neovim loads one copy of the SDK, and every plugin shares it. A user with two plugins, one built for 0.5 and one for 1.0, can only install one version. Pinning can't help them, as whichever version they pin is wrong for one plugin.

The SDK can't tell which version a plugin was written for unless the plugin says so, and a plugin released without saying so can't be told apart later. So this has to be in the first release.

## Decision

- A plugin names its version with `require("agentsdk").use({ plugin = "name", version = "0.1" })`, which returns the API for that version
- `require("agentsdk")` has the same functions, always at the latest version, for a plugin that skips `use()`. The docs give `use()` with a version as best practice, in every example and in the prompt for coding agents
- `version` is optional, and leaving it out means `"latest"`: the current API, with no check
- `use()` raises when the declared version is newer than the installed SDK, and the message says to update it
- A declared version older than `oldest` in `version.lua` gets the latest API. The user sees one warning per Neovim session that names the plugin
- A breaking change keeps the old way working, with a warning. Before 1.0, for at least one minor version. From 1.0, until the next major
- There is one core, always the latest. A translator converts an older plugin's calls going in, and its replies and events coming out. The first breaking change adds the first translator, and `use()` picks it by declared version
- Dropping a translator raises `oldest` in the same pull request
- A new feature needs no flag. An adapter that can't support it says so in `capabilities`

## Alternatives rejected

- **Ship each major version as its own module, like `agentsdk.v1`:** two plugins could use different ones, but every fix would be made twice
- **Return `nil, err` from `use()`:** a plugin that doesn't check it fails later with an unrelated Lua error
- **Require `use()`, or a `version` in it:** it would protect every plugin, but adds a step before a new author sees anything work
- **Stop a plugin whose version is no longer supported:** it gives a clear message, but breaks every plugin built for that version, even one that never used what was replaced
- **Rely on `pkg.json`:** `vim.pack` only checks its dependencies in `:checkhealth`

## Consequences

- A plugin that did use what was replaced fails with whatever Lua error that causes. The warning is the user's clue to why
- A plugin that skips `use()` or names no version can break on any update, and the SDK can't warn its user
- What plugins share can't be translated for one of them: the user's `setup()` config, and User events. Those must accept or send the old and new forms together
- A change in behaviour, rather than in names or shapes, may not be translatable
- release-please raises the minor version for a feature before 1.0, so "one minor version" can be a short time
- release-please now updates the version in `version.lua`, which ACP agents and MCP servers are sent too
