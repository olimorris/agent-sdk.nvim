---
date: 2026-12-21
topics: ["handlers", "sessions"]
paths: ["lua/agentsdk/session.lua", "doc/reference/events.mdx"]
---
# Sessions fire User events

A plugin's `on` handlers belong to the plugin that started the session. A user's config, a statusline or another plugin has no way to see that session, so it can't show that a reply is running or log what it cost. Every session now fires Neovim `User` autocmds named `"AgentSDK" .. Name`: `AgentSDKPrompt`, `AgentSDKToolCall`, `AgentSDKDone` and `AgentSDKError`. They sit beside the handlers (ADR 0006) and don't replace them.

The events fire from the shared session layer, so HTTP adapters and ACP agents fire the same patterns with the same `data` (ADR 0003). Each name and its fields come from the handler it fires beside, so an author who knows the handlers already knows the events.

## Considered options

- **Global observers through the handlers:** rejected. Handlers answer requests, and a second party answering a tool call would race the plugin
- **An event per chunk, like `text`:** rejected for now. It fires an autocmd per token, and nobody asked for it
- **Firing from each transport:** rejected. The two would drift, which is what ADR 0003 exists to stop

## Consequences

- Listeners only observe. `data` is plain data with no functions, so a listener can't answer a tool call, and changing it changes nothing the plugin sees
- `data.session` is a number, `session.id`, not the session object
- Nvim reports a listener that throws and runs the rest, and the reply carries on
