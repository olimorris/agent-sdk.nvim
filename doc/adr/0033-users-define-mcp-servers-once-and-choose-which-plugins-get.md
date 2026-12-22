---
date: 2026-12-22
topics: ["tools", "scope", "acp"]
paths: ["lua/agentsdk/mcp/**", "lua/agentsdk/session.lua", "lua/agentsdk/acp/**"]
amends: [1, 7]
---

# Users define MCP servers once and choose which plugins get them

## Context

A user's MCP servers only work with an agent, through `defaults.mcpServers` on its adapter. Over HTTP they do nothing, so a plugin that wants one has to write its own MCP client, which takes about 80 lines. [0032](0032-http-and-acp-get-the-same-capabilities-where-its-sensible.md) asks the SDK to close a gap like this where it's sensible.

Two things made the shape hard:

- **Reach:** a user with a database server doesn't want a spelling plugin to have it
- **Safety:** a plugin's author can't know what a user's server does. Agents label MCP tools `other` or `execute`, so a policy like `sdk.permissions.allow({ "read" })` rejects them all, and a policy that allows `other` allows too much

## Decision

The user defines each server in `agentsdk.setup()`, then names the ones a plugin gets, as they do with adapters ([0002](0002-users-configure-adapters-once.md)):

```lua
require("agentsdk").setup({
  mcp_servers = {
    database = {
      command = { "my-database-server" },
      allowed_tools = { "list_tables", "run_select" }, -- run without asking
    },
  },
})

require("your_plugin").setup({ adapter = "claude_code", mcp_servers = { "database" } })
```

The plugin passes the names on, in `sdk.session({ mcp_servers = config.mcp_servers })`. It never defines a server.

- **No names, no servers:** a session only gets the servers it's given
- **A plugin can default to a name,** such as `fetch`, when it can't work without that server. The user still defines the server, and can pass other names. Any other plugin leaves it to the user
- **An unknown name** ends the prompt in an `error` that says so, so the user sees their mistake in any plugin
- **On HTTP,** the SDK runs the server, offers its tools beside the plugin's own and runs each call. The plugin sees the call as it sees an agent's: `needs_result = false`, `kind = "other"`, the name `mcp__<server>__<tool>` and a `tool_update`
- **On ACP,** the SDK gives the server to the agent when the session starts, and the agent runs it
- **`allowed_tools`** lists the server's tools that run without asking. The SDK answers the agent's permission request for those itself. The model still sees the rest, such as `delete_rows`, but a call to one goes to the plugin's permission handler on both transports, and is rejected without one. With no `allowed_tools`, every call does
- **`env`** takes credentials as an adapter's does, so a plugin never sees them
- **Only stdio servers at first,** on MCP `2026-07-28` or the older versions that start with `initialize`

This changes part of [0001](0001-connection-layer-only.md) and [0007](0007-a-prompt-is-not-done-while-a-tool-call-is-unanswered.md), where the plugin decides what every tool call does. For an MCP tool, the user and the plugin's permission handler decide, and the SDK runs it. The SDK still ships no tools of its own.

## Alternatives rejected

- **Every plugin gets every server:** simplest for the user, but it gives each plugin tools it has no use for, and sends their definitions with every HTTP request
- **The plugin decides every call:** most policies would reject MCP tools until each author changed theirs
- **Adding a server allows all its tools:** one server can hold both a harmless read and a delete
- **Trusting a server's own `readOnlyHint`:** MCP says to treat it as untrusted unless the server is trusted
- **Plugins bring their own servers:** left for later. It needs an answer to who allows the tools of a server the user didn't choose
- **Leaving MCP to plugins:** each would write the same client, and it would only be tested on the servers its author uses

## Consequences

- A plugin supports MCP servers with one option, but it has to add that option. Without it, the user can't pass any
- The SDK now owns server processes, two eras of MCP, timeouts and crashes
- A server that can't start leaves the reply without its tools. The SDK logs why, as an agent wouldn't report it the same way
- `allowed_tools` needs to know which server a permission request is about, and each agent says so differently. For an agent the SDK doesn't recognise, the request goes to the plugin
- An agent can have its own settings that allow a tool, and then it never asks
- `defaults.mcpServers` stays for servers that only one agent should have, whatever the plugin
- `doc/transports.mdx` has to list what still differs once this is built
