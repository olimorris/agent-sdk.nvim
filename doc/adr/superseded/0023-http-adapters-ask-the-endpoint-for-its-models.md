---
date: 2026-12-21
topics: ["adapters"]
paths: ["lua/agentsdk/adapters/http/**", "lua/agentsdk/adapters/init.lua", "lua/agentsdk/http/**", "lua/agentsdk/extensions/copilot/models.lua"]
amends: [14]
superseded_by: [27]
---
# HTTP adapters can ask the endpoint for its models

## Context

[0014](0014-transports-and-adapters-are-ports-of-codecompanion.md) dropped model fetching from the port and kept CodeCompanion's `schema`. The model list then only changed when the SDK did, and an extension of `openai` listed OpenAI's models for another provider.

## Decision

- An adapter can have a `lifecycle.fetch_models` handler. It runs on a session's first prompt, and its list replaces `capabilities.models` on that session's adapter, as an ACP agent's list does
- The prompt never waits for it. If it fails, the adapter's own list stays and only the debug log says so
- An extension inherits the handler. Setting `models` to a list with entries turns it off, unless the extension sets its own
- Built-in adapters ship no `schema`. They have a default `model`, a `models` map and plain `parameters` ([0016](../0016-parameters-are-shared-by-http-and-acp.md)). A user's adapter can still use one

This replaces what 0014 says about model fetching and `schema`. The SDK also has its own log now, which 0014 left out. Why `schema` and logging changed wasn't recorded at the time.

## Alternatives rejected

- **Merge the fetched list with the hard-coded one:** the endpoint is the authority on what it serves
- **Fetch in `sdk.adapter()`:** fetching needs a `vim.async` task and resolved credentials, and neither exists yet

## Consequences

- Before the first prompt, `capabilities.models` can be out of date
- A fetched model that isn't in the `models` map has no flags, such as whether it reasons
