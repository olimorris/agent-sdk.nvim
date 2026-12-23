<!-- panvimdoc-ignore-start -->
<p align="center">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="doc/images/banner-dark.png" />
<img src="doc/images/banner-light.png" alt="AgentSDK.nvim. The SDK for connecting Neovim plugins to LLMs and agents, over HTTP and ACP" />
</picture>
</p>

<!-- panvimdoc-ignore-end -->

Build a Neovim plugin that talks to LLMs and agents in under 100 lines of Lua.

AgentSDK.nvim connects your plugin to LLMs and agents, over HTTP and [ACP](https://agentclientprotocol.com). It handles streaming, history, credentials, MCP, and so much more.

All you need to do is build the Neovim side of the plugin.

Requires Neovim 0.13 or later.

> [!WARNING]
> AgentSDK is in beta, and its Lua functions will change before 1.0. If your plugin [names the AgentSDK version](https://agentsdk.olimorris.dev/installation#set-the-version) it was built for, the old functions keep working for at least one minor version. See [Versions](https://agentsdk.olimorris.dev/reference/versions).

## Features

- :electric_plug: Connects to LLMs and agents through one API
- :key: Shares one set of adapters and API keys across plugins
- :ocean: Streams replies into your handlers
- :speech_balloon: Keeps the conversation history
- :wrench: Passes tool calls and permission requests to your plugin
- :test_tube: Tests your plugin with no network or API keys

## What you can build

Each walkthrough builds a working plugin in one Lua file:

- [Summarize a web page](https://agentsdk.olimorris.dev/walkthroughs/summarize-page) into the user's buffer, in 61 lines
- [Explain a file or selection](https://agentsdk.olimorris.dev/walkthroughs/code-review) in a split, in 70 lines
- [Fix spelling](https://agentsdk.olimorris.dev/walkthroughs/fix-spelling) with a tool that edits the buffer, in 72 lines
- [Chat with a model or agent](https://agentsdk.olimorris.dev/walkthroughs/chat-plugin) in a buffer, in 104 lines
- [Ask before each change](https://agentsdk.olimorris.dev/walkthroughs/ask-permission) a model makes to a to-do list, in 175 lines

To use AI in Neovim today, install [CodeCompanion.nvim](https://github.com/olimorris/codecompanion.nvim). AgentSDK is for building your own plugin. It started from CodeCompanion's adapter code, and CodeCompanion will move to AgentSDK once its API settles.

## Getting started

Everything you need to know about AgentSDK (installation, configuration, and usage) is in the [docs](https://agentsdk.olimorris.dev):

- [Build a plugin](https://agentsdk.olimorris.dev/build/quickstart), if you write plugins
- [Configure adapters](https://agentsdk.olimorris.dev/configure/adapters), if you use a plugin built on AgentSDK
- [Supported providers and agents](https://agentsdk.olimorris.dev/configure/supported), to see what works today

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request. Pull requests that add an adapter are declined.

## License

[MIT](LICENSE)
