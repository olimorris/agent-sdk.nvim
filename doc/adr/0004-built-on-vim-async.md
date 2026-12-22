---
date: 2026-11-15
topics: ["sessions"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/utils/async.lua", "lua/agentsdk/http/**", "lua/agentsdk/acp/**"]
---
# Built on vim.async, which requires Neovim 0.13

`session:prompt()` returns a `vim.async` task, and closing the task stops the reply. This gives plugins cancellation and structured concurrency from Neovim itself. The cost was requiring Neovim nightly until `vim.async` shipped in Neovim 0.13.0, now the minimum version.

Events and handlers are the base API. `session:ask()` is a thin wrapper for code that reads better top to bottom, and returns `reply, err` where `vim.async.await` would raise.

## Considered options

- **Callbacks only:** rejected. Every plugin would write its own cancellation
- **A coroutine library such as plenary.async or nio:** rejected. It adds a dependency for something Neovim is about to provide
