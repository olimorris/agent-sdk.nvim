---
date: 2026-12-22
topics: ["versioning", "testing"]
paths: ["tests/contracts/**", "scripts/check_contracts.lua", "scripts/minimal_init.lua", "doc/reference/versions.mdx", "lua/agentsdk/version.lua", "lua/agentsdk/plugin.lua", "lua/agentsdk/init.lua"]
---

# Frozen contracts hold the SDK to each released version

## Context

[0034](0034-plugins-name-the-version-they-were-built-for.md) promises that a plugin's declared version keeps working for a time. The main tests can't hold us to that, as they change along with the API: a pull request that renames a field renames it in the tests too, and passes.

## Decision

- Each minor version that adds to the API or changes it has a contract, `tests/contracts/test_<major>_<minor>.lua`. It uses the SDK as a plugin built for that version would, and checks what the plugin sees
- A released contract is frozen. Lines can be added, for a promise nobody wrote down, but not changed or removed. When one fails, the SDK is fixed
- `make check_contracts` compares each contract with the last release's tag, and CI runs it. A contract can only be deleted once `oldest` is past its version
- A contract checks that a field is there, not that no others are, so new fields don't break it
- It uses only documented API and the fakes in `tests/`. The fakes stand in for curl, an agent and an MCP server, and can be changed to suit the SDK's internals
- It also covers what has no declared version: `setup()`, User events, custom adapters and saved sessions
- What the promise covers is public, in `doc/reference/versions.mdx`

## Alternatives rejected

- **Run the last release's whole test suite:** most of it tests internals, which are free to change, so it would fail on safe changes
- **Compare a list of the API's names:** it would catch a renamed function, but not a field that stops arriving or a handler that runs at the wrong time
- **Leave it to review:** an edited test looks like any other in a diff

## Consequences

- A breaking change costs a translator before it can be merged
- Behaviour nobody wrote down can still break. When someone reports one we want to keep, it's added to the contract
- Contracts replay scripted messages, so they don't notice when a provider or agent changes what it sends
- Nothing is frozen until the first release tag, so 0.1's contract can still change until then
- The fakes aren't frozen, so a change to one can hide a break. Review those with care
