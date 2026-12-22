---
date: 2026-12-22
topics: ["history", "sessions", "tools"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/http/init.lua", "doc/reference/sessions.mdx"]
supersedes: [8]
amends: [5, 7]
---
# A failed prompt keeps its finished tool calls

## Context

[0008](superseded/0008-a-failed-prompt-adds-nothing-to-the-history.md) left the history untouched when a prompt failed. But one prompt can run many rounds of tools ([0007](0007-a-prompt-is-not-done-while-a-tool-call-is-unanswered.md)). If a tool edited a file and the next request failed, the model forgot the edit, and a retry could make it twice.

## Decision

- A prompt that errors or is stopped keeps the prompt and its finished tool calls in the history. The unfinished reply is dropped
- If no tool call finished, the history stays exactly as it was, as before
- Over HTTP, a call is finished once the plugin answers it. If only some calls in a reply were answered, the whole set is kept, and each of the others gets an error as its result
- On ACP, a call is finished when the agent reports it `completed` or `failed`. `session.messages` then records the prompt and what the SDK saw of the reply
- The error carries `prompt`, what the plugin sent, and `retry`, what to send to try again. `retry` is the prompt when nothing was kept, and otherwise asks the model to continue
- No tool runs until the arguments of every call in the reply can be read

This replaces 0005's rule that a failed prompt adds nothing, and 0007's that the history only changes when the prompt finishes.

## Alternatives rejected

- **Leave the history empty and list the finished calls on the error:** every plugin would have to put them back itself, and a plugin that didn't would lose them
- **Keep the unfinished reply too:** a half-finished answer would go back to the model as if it were complete
- **A `session:continue()` method:** an ACP agent can only be sent a prompt, so it would have to send one anyway

## Consequences

- `done` still means a reply was added. `error` no longer means nothing was
- Sending `prompt` again after a tool call finished puts the user's message in the history twice. Plugins should send `retry`
- The history can end in a tool result, so the next request has a user message straight after one. A strict OpenAI-compatible provider could refuse that, and this hasn't been tested against real providers
- On ACP, an agent can hold a failed prompt the SDK didn't record. If no tool call finished, `retry` can still send it twice
