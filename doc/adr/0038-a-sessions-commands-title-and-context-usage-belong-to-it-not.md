---
date: 2026-12-22
topics: ["sessions", "handlers", "acp"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/store.lua", "lua/agentsdk/acp/init.lua", "doc/configure/custom-adapters.mdx", "doc/transports.mdx"]
amends: [9, 36]
---

# A session's commands, title and context usage belong to it, not to a reply

## Context

An ACP agent sends its slash commands, its title for the session and how full its context is in `session/update`. The SDK ignored all three, so a plugin couldn't complete a command, name a chat or warn that the context was filling up.

They don't fit the events a session had. Each of those belonged to one reply, so it was dropped with no prompt in progress and held when `stream = false`. An agent sends its commands as soon as its session opens, and can rename the session or compact its context between prompts.

## Decision

- Three handlers, `on.available_commands`, `on.title` and `on.context_usage`, each with a field of the same name on the session. The field is set before the handler runs
- They run whenever the value arrives: after `session:connect()`, during a prompt, between prompts, after a prompt is stopped, and while a past session resumes. `stream = false` never holds them. A prompt's `on` still replaces the session's while that prompt runs
- The names are the ones the SDK already uses on HTTP ([0003](0003-one-session-api-for-http-and-acp.md)). `title` is a past session's field. `context_window` is the field in a model's `meta`, where ACP says `size`. Slash commands have no HTTP counterpart, so they keep ACP's name
- `context_usage` is `{ used, context_window }`. It's separate from `usage`, which counts what a prompt cost and adds up its requests. `context_window` is `nil` when unknown, which includes an agent that sends 0
- HTTP gets what the SDK can work out ([0032](0032-http-and-acp-get-the-same-capabilities-where-its-sensible.md)):
  - The title is the first line of the first prompt, by the rule `sdk.past_sessions()` uses, whether or not the session is saved. It follows the history, so it changes when that first prompt does
  - `used` is the latest request's `input_tokens` plus `output_tokens`, which is what the next request starts from. `context_window` comes from the model's entry in `adapter.models`, and follows the model when `session:set_option()` changes it
  - There are no slash commands. The list stays empty and the handler never runs
- A connection reports these through the `emit` in its `connect` options, which works with no request running. A request's own `emit` takes them too
- A connection that fails to open takes what it said with it, as the next one starts a new conversation

This replaces two rules. [0009](0009-streaming-and-non-streaming-share-handlers.md) has `stream = false` deliver every event in one burst, and these three now arrive when they're sent. [0036](0036-a-session-connects-on-its-first-prompt-or-earlier-if-the.md) says connecting runs no handlers. [0037](0037-a-sessions-options-can-be-read-and-changed-between-prompts.md) added `on.options`, and an agent that's connecting can now run these three too, so four handlers can run and no others. A failed connection still goes only to the task.

## Alternatives rejected

- **Fields with no handlers:** the plugin would have to poll for a value that changes with no prompt running
- **One `session_update` handler:** every plugin would have to check which of the three had changed
- **Put context usage in `usage`:** `done` adds up a prompt's requests, and the sum of two contexts isn't the size of either
- **ACP only:** a chat's title and its context meter would then depend on the user's adapter, when the SDK already has the data for both
- **Ask the model to write a title on HTTP:** it costs the user a request the plugin didn't make

## Consequences

- A plugin's three handlers can run when no reply is in progress, so they mustn't assume there's one to write to
- On HTTP, `context_window` is `nil` for a model whose entry has none, as with the built-in `anthropic` models. The plugin can still show `used`
- An adapter whose `usage` leaves something out, such as reasoning, gives a `used` that's too low
