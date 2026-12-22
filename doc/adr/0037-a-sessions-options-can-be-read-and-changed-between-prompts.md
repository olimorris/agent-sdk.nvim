---
date: 2026-12-22
topics: ["sessions", "acp", "adapters"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/acp/config_options.lua", "lua/agentsdk/acp/init.lua", "lua/agentsdk/http/init.lua", "lua/agentsdk/adapters/http/*.lua"]
amends: [16, 36]
---

# A session's options can be read and changed between prompts

## Context

A session took `mode`, `model` and `thought_level` when it started ([0016](0016-parameters-are-shared-by-http-and-acp.md)), and nothing could change them after that. A plugin couldn't show the user which model was in use, or what else they could pick, and switching meant a new session with none of the history.

An ACP agent already lists its options, takes changes to them, and reports its own. HTTP has no such list, but every request carries the model and thought level, so changing them needs nothing from the provider.

## Decision

- `session.options` is an ordered, read-only list of `{ id, name, value, choices }`, with each choice as `{ value, name }`. It's `{}` until the session connects, by its first prompt, a resume or `session:connect()`
- `session:set_option({ id, value })` returns a task that ends with `true`, or `false` and a message for the user. It works between prompts, and raises during a reply or on a closed session, as `session:prompt()` does
- `on.options` runs with the whole list whenever it changes, whoever changed it, and never when it's the same
- An option in ACP's `mode`, `model` or `thought_level` category has that name as its `id` on both transports. The first in a category gets the name. The rest keep the agent's own id
- The session's field of the same name follows the option, so `session.model` and User events are right after a change
- Changes run one at a time, in order. A prompt sent straight after one waits for it. Closing the task only stops the wait, as the agent may already have the change
- On ACP, the agent's answer replaces the whole list. A value it doesn't offer is refused before it's sent
- Over HTTP, no request is sent. A value that isn't listed is accepted, as model lists can be incomplete, and the provider returns its own error on the next prompt
- Each built-in HTTP adapter lists its provider's levels in `thought_levels`. It's one list per adapter, and an extension can replace it, or drop it with `false`
- An adapter with its own `connect` has no options, unless it hands the work to the SDK's

This adds to 0016, whose settings still apply when a session starts. It replaces 0036's "Connecting runs no handlers": `session:connect()` now runs `on.options`. The handlers for a session's title, context usage and slash commands can run then too ([0038](0038-a-sessions-commands-title-and-context-usage-belong-to-it-not.md)), and still no others.

## Alternatives rejected

- **Set `session.model` directly:** an agent can refuse a value or take time to answer, and an assignment can't report either
- **`session:set_model()` and one method per setting:** agents have options of their own, such as Codex's speed, which would have no method
- **Give the handler only what changed:** one option can change another's choices, so a plugin would have to merge the lists itself
- **A User event:** only the plugin that owns the session can act on a change, and a listener already gets the model with every event
- **Refuse unlisted values over HTTP:** a model released yesterday would need an SDK update before anyone could switch to it
- **Levels per model:** every new model would need its own list, and an endpoint's fetched models have no details to build one from

## Consequences

- A plugin writes one options menu for both transports
- A model can refuse a level that its adapter lists. The user then sees the provider's error on the next prompt
- `thought_levels` must be kept up to date with each provider's docs
- Options without a list of values, such as on/off ones, aren't shown
- An agent that only supports ACP's older `session/set_mode` and `session/set_model` has no options
