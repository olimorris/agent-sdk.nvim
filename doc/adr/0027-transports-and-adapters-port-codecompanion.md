---
date: 2026-12-22
topics: ["adapters", "history", "acp"]
paths: ["lua/agentsdk/adapters/**", "lua/agentsdk/http/**", "lua/agentsdk/acp/**", "lua/agentsdk/extensions/**", "lua/agentsdk/utils/curl.lua"]
supersedes: [12, 14, 23]
amends: [5]
amended_by: [36, 41, 42]
---
# Transports and adapters are ports of CodeCompanion's, in a new repo

## Context

CodeCompanion's adapter layer has been stable for over a year, and plugins already use it as an unofficial SDK. The SDK's first clients were rewrites that only borrowed its ideas.

## Decision

- Port CodeCompanion's files, keeping their structure and handler names, so a fix can be carried either way. Each file's header names its source. The ACP client keeps the flow but is slimmer
- Leave out what the SDK has no use for: chat buffer events, server-side tools and compaction
- The history uses CodeCompanion's message format. Adapters rebuild a provider's blocks from it, with opaque data such as signatures in `_data`. This replaces 0005's line that reply blocks are stored as received
- CodeCompanion stays as it is until the SDK settles, then adopts it with a shim

The SDK differs from CodeCompanion here:

- Settings go in `parameters` ([0016](0016-parameters-are-shared-by-http-and-acp.md)), and built-in adapters ship no `schema`. A user's adapter can still have one. Why `schema` was dropped wasn't recorded
- An adapter can fetch its models from the endpoint. This runs on a session's first prompt, as on ACP, and never delays or fails it

## Alternatives rejected

- **Extract the SDK from CodeCompanion in place:** its adapters are tied to its chat buffer and config, and its users would break while the SDK's API moves
- **Merge fetched models with the adapter's own list:** the endpoint is the authority on what it serves

## Consequences

- Until the first prompt, or if the fetch fails, the model list can be out of date
