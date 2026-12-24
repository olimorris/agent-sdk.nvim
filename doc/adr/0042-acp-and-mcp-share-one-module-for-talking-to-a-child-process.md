---
date: 2026-12-24
topics: ["acp", "tools"]
paths: ["lua/agentsdk/utils/json_rpc.lua", "lua/agentsdk/acp/init.lua", "lua/agentsdk/mcp/init.lua"]
amends: [27]
---

# ACP and MCP share one module for talking to a child process

## Context

The ACP client and the MCP client each ran a child process and spoke JSON-RPC over its stdio, with their own copy of the same code. A bug in one was usually in the other, and had to be found and fixed twice. ACP's copy kept CodeCompanion's structure, as [0027](0027-transports-and-adapters-port-codecompanion.md) asks, so a fix could be carried between the two projects.

## Decision

- `lua/agentsdk/utils/json_rpc.lua` starts and stops the process, reads its messages, matches replies to requests, and times out, cancels or fails the requests that get none. ACP and MCP both use it, and neither keeps its own copy
- The module knows nothing about ACP or MCP. It says why a request failed, and each caller writes its own error and its own log lines
- ACP's process and JSON-RPC code no longer keeps CodeCompanion's structure, which changes that part of 0027. The rest of the ACP client still does
- There are two ways to stop a process. An agent gets SIGTERM straight away. An MCP server's stdin closes first, and it gets SIGTERM only if it's still running after 2 seconds. Either gets SIGKILL 2 seconds after a SIGTERM it ignores

## Alternatives rejected

- **Keep both copies:** ACP's stays close to CodeCompanion's, but every process bug has to be fixed twice in this repo
- **Have the module write the errors and log lines:** ACP's errors are strings that can include stderr, and MCP's are tables that must not, as stderr can hold a credential and the message can reach a model

## Consequences

- A fix to how CodeCompanion runs an agent's process can't be carried across as is. Someone has to work out whether the bug exists here, then fix it in the shared module. The same goes the other way
- A change to the shared module affects every agent and every MCP server, so test both
- The module must never put stderr in a request's failure or log anything itself. Each caller decides what's safe to show
