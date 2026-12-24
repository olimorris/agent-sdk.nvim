---
date: 2026-12-22
topics: ["sessions", "handlers", "history"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/history.lua", "lua/agentsdk/acp/init.lua", "lua/agentsdk/init.lua"]
---

# A past session replays through the plugin's handlers

## Context

Agents keep their sessions after they end. A plugin that wants a `/resume` command needs to list them, reopen one and show the user the old conversation. ACP's `session/load` sends that conversation back as the same updates a live reply uses, plus the user's own prompts, which a live reply never carries.

HTTP providers keep nothing. How HTTP gets the same calls is in [0032](0032-http-and-acp-get-the-same-capabilities-where-its-sensible.md).

## Decision

- `sdk.past_sessions(adapter)` lists them for the current directory, in an agent process of its own that ends once they're listed
- `session:resume({ id, on })` reopens one in a session that hasn't started. It returns a task and ends in exactly one `done` or one `error`, like a prompt
- The old conversation arrives through the plugin's existing handlers. One new handler, `prompt`, gets each of the user's prompts, whole rather than in chunks
- `done` receives the last reply, and `session.messages` then holds the whole conversation
- A failed or stopped resume adds nothing to the history and stops the agent, so the session can resume or prompt afresh
- Resuming fires no User events (ADR 0020), as a listener has already seen those prompts and tool calls
- When an agent supports neither, listing returns `nil, err` and resuming ends in an `error`. Neither raises
- The SDK has no command or picker for it. Those are the plugin's (ADR 0001)

## Alternatives rejected

- **Only fill `session.messages`, and leave the plugin to draw it:** every plugin would write a second way to show a conversation, and the messages don't hold a tool call's title or kind
- **`sdk.session({ resume = id })`:** a session connects on its first prompt, so the old conversation wouldn't show until the user had sent something
- **A `done` for every old reply:** plugins act on `done`, such as sending a queued prompt or a notification, and would do so once per old reply
- **Fall back to ACP's `session/resume`, which replays nothing:** the user would see an empty conversation with no sign that the agent remembers it

## Consequences

- A plugin's handlers show an old conversation with no new code beyond `prompt`
- A plugin that does something lasting in `text` or `request.tool_call`, such as logging, does it again on a resume unless it passes its own `on`
- Listing and then resuming starts the agent twice
- An agent that supports `session/resume` but not `session/load` can't be resumed
