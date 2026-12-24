---
date: 2026-12-22
topics: ["history", "sessions", "tools"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/history.lua", "lua/agentsdk/http/init.lua", "doc/reference/sessions.mdx"]
supersedes: [8]
amends: [5, 7]
---
# A failed prompt keeps its finished tool calls

## Context

[0008](superseded/0008-a-failed-prompt-adds-nothing-to-the-history.md) left the history untouched when a prompt failed. If a tool had already edited a file, the model forgot the edit, and a retry could make it twice.

## Decision

- A prompt that errors or is stopped keeps the prompt and its finished tool calls in the history, and drops the unfinished reply. If no tool call finished, nothing is added
- The error carries `retry`, what to send to try again, beside the original `prompt`
- This replaces what 0005 says about failed prompts, and 0007's rule that the history only changes when a prompt finishes

## Alternatives rejected

- **Only list the finished calls on the error:** a plugin that didn't put them back would lose them
- **Keep the unfinished reply:** the model would read half an answer as a complete one
- **A `session:continue()` method:** an ACP agent only takes prompts, so it would have to send one anyway

## Consequences

- Resending `prompt` after a tool call finished puts the user's message in the history twice
- The next request can have a user message straight after a tool result. A strict OpenAI-compatible provider could refuse it, and this is untested
- An ACP agent keeps its own history, so if no tool call finished, it can still see a retried prompt twice
