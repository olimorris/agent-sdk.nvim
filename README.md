<!-- panvimdoc-ignore-start -->

# Agent SDK

<p align="center">
<img src="https://github.com/user-attachments/assets/8f4576e6-8313-401a-b114-db0f7f3b793b" alt="agent-sdk.nvim" />
</p>

<!-- panvimdoc-ignore-end -->

Every Neovim plugin that talks to an LLM writes its own HTTP client, stream parser, history, and credential handling. Its users then set up their API keys again, once per plugin.

Agent SDK does that work once. It's an SDK enabling you to connect Neovim plugins to LLMs and agents via HTTP and [ACP](https://agentclientprotocol.com). Like [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) was for early Neovim plugin devs.

> [!WARNING]
> Agent SDK is in beta, and the API may change.

**[Read the docs](https://agent-sdk.olimorris.dev)**, or go straight to:

- [Build a plugin](https://agent-sdk.olimorris.dev/build/quickstart), if you write plugins
- [Configure adapters](https://agent-sdk.olimorris.dev/configure/adapters), if you use a plugin built on Agent SDK
- [CONTRIBUTING.md](CONTRIBUTING.md), if you want to change the SDK

## Features

- :electric_plug: Connects to LLMs and agents through one API
- :key: Shares one set of adapters and API keys across plugins
- :ocean: Streams replies into your handlers
- :speech_balloon: Keeps the conversation history
- :wrench: Passes tool calls and permission requests to your plugin
- :test_tube: Tests your plugin with no network or API keys

## Installation

You need:

- Neovim 0.13 or later
- `curl`, for HTTP adapters
- The agent itself, for ACP adapters

With `vim.pack`:

```lua
vim.pack.add({ "https://github.com/olimorris/agent-sdk.nvim" })
```

With [lazy.nvim](https://github.com/folke/lazy.nvim), as a dependency of your plugin:

```lua
{
  "you/your_plugin",
  dependencies = { "olimorris/agent-sdk.nvim" },
}
```

## Usage

The user sets up their adapters once, in their Neovim config:

```lua
require("agent_sdk").setup({
  adapters = {
    anthropic = {
      base = "anthropic",
      env = { api_key = "ANTHROPIC_API_KEY" },
    },
  },
})
```

Then they tell your plugin which one to use:

```lua
require("your_plugin").setup({ adapter = "anthropic" })
```

Your plugin uses whichever adapter they named. It starts a session and sends it prompts:

```lua
local sdk = require("agent_sdk")

local M = {}

local config = {}

function M.setup(opts)
  config = opts or {}
end

function M.haiku()
  local adapter, err = sdk.adapter(config.adapter)
  if not adapter then
    return vim.notify(err, vim.log.levels.ERROR)
  end

  local session
  session = sdk.session({
    adapter = adapter,
    on = {
      done = function(data)
        vim.notify(data.text)
        session:close()
      end,
      error = function(data)
        vim.notify(data.message, vim.log.levels.ERROR)
        session:close()
      end,
    },
  })

  session:prompt("Write a haiku about Neovim")
end

return M
```

Your plugin can also let the user [pick a model](https://agent-sdk.olimorris.dev/configure/adapters#choosing-a-model-in-a-plugin) for it alone.

The same code works when the user picks an agent, like Claude Code. To build a full plugin, follow the [chat plugin walkthrough](https://agent-sdk.olimorris.dev/walkthroughs/chat-plugin).

## Adapters

Agent SDK ships one adapter per API format. Any other provider extends one of them, in your config or in its own plugin. Pull requests that add a vendor adapter are declined. See [supported providers and agents](https://agent-sdk.olimorris.dev/configure/supported) for what works today.

## License

[MIT](LICENSE)
