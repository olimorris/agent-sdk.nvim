---
date: 2026-12-21
topics: ["acp", "tools"]
paths: ["lua/agentsdk/acp/init.lua", "doc/reference/tool-calls.mdx"]
amends: [17]
---
# An agent's own `_meta` can fill a shared field

## Context

[0017](0017-one-acp-adapter.md) made every agent config on top of one `acp` adapter, with no code per agent. When Claude Code runs a subagent, that subagent's tool calls look like top-level ones to a plugin. Claude Code reports which call started them, but only in its own `_meta.claudeCode.parentToolUseId`.

## Decision

The ACP client reads that field and sets `parent_id` on the tool call. This is the exception to 0017: agent-specific code is allowed in `to_tool_call` when it only maps an agent's `_meta` to a field every agent could fill. Starting, configuring and signing in to an agent stay config.

`meta` still passes through unchanged. `parent_id` is `nil` on agents that don't report a parent, and on HTTP, which has no subagents.

## Alternatives rejected

- **Leave plugins to read `meta`:** every plugin would need code for each agent, which [0003](0003-one-session-api-for-http-and-acp.md) exists to prevent
- **Code for Codex too:** its ACP adapter drops subagent events and reports no parent, so there is nothing to map

## Consequences

- If Claude Code renames the field, `parent_id` goes back to `nil` and nothing else breaks
