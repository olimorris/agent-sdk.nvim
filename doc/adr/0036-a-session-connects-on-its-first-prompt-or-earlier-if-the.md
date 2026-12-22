---
date: 2026-12-22
topics: ["sessions", "acp", "adapters"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/acp/init.lua", "lua/agentsdk/http/init.lua", "doc/configure/custom-adapters.mdx"]
amends: [27, 31]
amended_by: [37, 38]
---

# A session connects on its first prompt, or earlier if the plugin asks

## Context

A session connected on its first prompt and at no other time. A plugin that opens a chat could show no models for an agent, and only the list an HTTP adapter ships with, until the user had sent something. [0027](0027-transports-and-adapters-port-codecompanion.md) and [0031](0031-an-agent-calls-a-plugins-tools-through-mcp-over-acp.md) both accepted that as a cost: an adapter's models, and whether an agent takes the plugin's tools, were only known after the first prompt.

Connecting isn't free. It starts a process on ACP, sends an HTTP request on some adapters, and can make a password manager ask the user for a credential.

## Decision

- `session:connect()` connects a session before its first prompt. It's optional, and a session that never calls it connects on its first prompt as before
- The call is the same on both transports. On ACP it starts the agent and opens its session, with the MCP servers and tools the first prompt would have given it. On HTTP it fetches the model list, where the adapter can, and nothing else
- It returns a `vim.async` task that ends with `true`, or `nil` and a message for the user. `adapter.capabilities` is up to date by then
- A failure goes to the task and never to the `error` handler, which ends a prompt. Connecting runs no handlers, fires no User events, and adds nothing to the history
- A failed model fetch still counts as connected, as prompts work without it. A prompt never waits for the fetch
- A session has one connection, however it was asked for. A prompt sent while it's connecting uses it, and so does a second `connect()`
- After a failure, the next prompt or `connect()` tries again
- Closing the task only stops the wait, as a prompt may be using the connection. `session:close()` stops the connecting itself
- A connection can have an `open()` method for this. Without one, creating the connection is all `connect()` does, so a complete adapter written before this still works

This replaces 0027's "This runs on a session's first prompt" and 0031's "A plugin only learns whether an agent takes its tools after the first prompt has started it". Both now happen on the first prompt or on `connect()`, whichever is first.

[0030](0030-a-past-session-replays-through-the-plugins-handlers.md) stands. It has `session:resume()` reopen a past session in one that hasn't started, and a connected session has started: its agent already has a new, empty conversation. So `resume()` raises after `connect()`, as it does after a prompt. A resume connects the session itself, so it needs no `connect()` first.

## Alternatives rejected

- **Connect in `sdk.session()`:** every plugin would pay for a process and a credential prompt, even for a session the user never sends anything in
- **An option, like `sdk.session({ connect = true })`:** it has nowhere to return a failure, or to say when the models are ready
- **A `connected` handler or a User event:** a plugin would need a second handler for its failure, when the task already carries both
- **Send connection failures to the `error` handler:** plugins use it to end a prompt, restore the user's text and offer a retry, and there's no prompt here
- **Do nothing on HTTP:** the plugin's model list would then depend on the transport, which [0003](0003-one-session-api-for-http-and-acp.md) rules out
- **Start MCP servers on HTTP too:** they add nothing to the capabilities, and the first prompt already waits for them

## Consequences

- A plugin can show an agent's models as soon as its chat opens, and the first reply arrives sooner on ACP
- A plugin that connects early asks the user for credentials early, and leaves an agent running even if they never send a prompt
- A plugin that offers `/resume` must do it in a new session once it has connected one
- The session's `mode`, `model`, `system_prompt` and `tools` reach an agent when it connects, so they must be set by then
