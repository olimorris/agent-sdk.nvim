---
date: 2026-12-21
topics: ["adapters"]
paths: ["lua/agentsdk/extensions/**", "lua/agentsdk/adapters/init.lua"]
amends: [15, 18]
superseded_by: [26]
---
# Extensions the SDK ships are plain tables

## Context

[0018](../0018-adapters-name-their-base.md) replaced `extend()` with `base`, and said `base` names a built-in. The amendment to [0015](0015-one-adapter-per-api-format.md) then allowed the SDK to ship extensions, and described them as built with `extend()`, which doesn't exist here.

## Decision

An extension the SDK ships is a table with a `base`, like one in a user's config. It lives in `agentsdk.extensions`, and the user loads it themselves: `copilot = require("agentsdk.extensions.copilot")`.

`base` takes that table too, so a user can change a shipped extension the way they change a built-in. A string still only names a built-in.

This replaces every mention of `extend()` in 0015's amendment, and 0018's rule that `base` is always a built-in's name. The rest of both stands: a shipped extension uses only what any extension can.

## Alternatives rejected

- **Load Copilot by name, as `copilot = "copilot"`:** the first plan. It makes Copilot a built-in adapter, and 0015 allows those only for an API format

## Consequences

- A user of a shipped extension writes one `require`, which 0018 removed for built-ins
