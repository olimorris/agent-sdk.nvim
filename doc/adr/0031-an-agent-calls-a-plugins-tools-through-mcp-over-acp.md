---
date: 2026-12-22
topics: ["acp", "tools"]
paths: ["lua/agentsdk/acp/**", "lua/agentsdk/session.lua", "doc/reference/tool-calls.mdx"]
amends: [3, 19]
amended_by: [36]
---

# An agent calls a plugin's tools through MCP over ACP

## Context

[0019](0019-tools-are-defined-once-in-the-format-the-apis-share.md) let a model over HTTP call a plugin's tools, but an ACP agent ignored them. A plugin built around its own tool didn't work when the user picked an agent, which [0003](0003-one-session-api-for-http-and-acp.md) exists to prevent.

ACP has a draft for this, [MCP over ACP](https://agentclientprotocol.com/rfds/mcp-over-acp): the client declares an MCP server in `session/new` and answers the agent's `mcp/message` requests on the connection it already has. Claude Code and Codex support it on ACP v1. Gemini CLI doesn't.

## Decision

When a session has `tools` and the agent reports `mcpCapabilities.acp`, the SDK declares one MCP server named `agentsdk` and serves the tools itself. The plugin sees what it sees over HTTP:

- A call reaches `on.request.tool_call` once, when the agent asks for the tool to run, with `needs_result = true`. The agent's own reports of that call are dropped
- `tool_update` is sent when the plugin answers
- A reopened session gets the tools too. Its replayed calls carry the plugin's own tool name and arguments, with `needs_result = false`
- The SDK allows the agent's permission request for the plugin's own tools. The plugin runs the tool, so its handler already decides. Every other request still goes to the plugin

`adapter.capabilities.tools` becomes `true` once such an agent has started. An agent without support still ignores the tools.

## Alternatives rejected

- **Move to ACP v2:** it doesn't add this, as MCP over ACP is a draft on both versions. v2 is in preview, removes the file requests of [0021](0021-plugins-can-answer-an-agents-file-requests.md), and would be needed alongside v1 for agents like Gemini CLI
- **Run an HTTP or stdio MCP server:** it would reach Gemini CLI too, but needs a port and a token, or a second process that talks back to Neovim
- **Pass permission requests for the plugin's tools to the plugin:** agents give these calls the kind `other` or `execute`, so `sdk.permissions.allow({ "read" })` would reject the plugin's own tools

## Consequences

- The transport is a draft, so an agent's update can break it. Only `lua/agentsdk/acp/tools.lua` and the `mcp/message` handler know its shape
- Agents report MCP tools in different ways, so `tools.is_own` has a check for Claude Code and one for Codex. An agent it doesn't recognise would send the plugin the call twice, first with `needs_result = false`
- Claude Code drops a tool call that's quiet for too long, such as while the user decides whether to allow it. The SDK sends `notifications/progress` every 30 seconds until the plugin answers
- Codex starts a session without waiting for its MCP servers, so `session/new` carries Codex's `_meta.mcpStartupAwaitTimeoutMs`. Other agents ignore it
- A plugin only learns whether an agent takes its tools after the first prompt has started it
