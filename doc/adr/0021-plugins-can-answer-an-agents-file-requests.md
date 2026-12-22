---
date: 2026-12-21
topics: ["acp", "handlers"]
paths: ["lua/agentsdk/acp/**", "lua/agentsdk/session.lua", "doc/reference/files.mdx"]
amends: [11]
---
# Plugins can answer an ACP agent's file requests

ADR 0011 kept `on.request.read_file` and `on.request.write_file` reserved and unbuilt. An agent read from disk, so it never saw a buffer's unsaved changes. A plugin that shows the user an edited buffer and asks an agent about it got answers about the saved file instead.

A plugin can now supply either handler. Only then does the SDK tell the agent the editor can read or write text files, and it routes the agent's `fs/read_text_file` and `fs/write_text_file` requests to that handler. The SDK still ships no file access of its own. Each handler gives the plugin ACP's fields and answers with `respond` or `fail`, like every other request (ADR 0006).

Terminals stay unsupported, for the reasons in ADR 0011.

## Considered options

- **Built-in handlers that read buffers and disk:** rejected. That's file access inside a library whose scope is the connection (ADR 0001), and each plugin has its own idea of which buffer a path means
- **Advertise both capabilities whenever either handler exists:** rejected. An agent that thinks it can write through the editor gets an error for every write the plugin can't handle

## Consequences

- The capability is decided from the session's `on`, as `initialize` is sent once per agent process. A prompt's own handler replaces the session's for routing, but on its own doesn't turn the capability on
- A file request the plugin hasn't answered when the prompt ends or is stopped gets an error, as an unanswered permission request is cancelled (ADR 0007). A later answer is ignored
- HTTP adapters never send these requests, so the fields keep ACP's names: `path`, `line`, `limit` and `content`
