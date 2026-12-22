<!-- panvimdoc-ignore-start -->
<p align="center">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="doc/images/banner-dark.png" />
<img src="doc/images/banner-light.png" alt="AgentSDK.nvim. The SDK for connecting Neovim plugins to LLMs and agents, over HTTP and ACP" />
</picture>
</p>

<!-- panvimdoc-ignore-end -->

AgentSDK.nvim connects your plugin to LLMs and agents, over HTTP and [ACP](https://agentclientprotocol.com). It handles streaming, history, credentials, MCP, and so much more.

All you need to do is build the Neovim side of the plugin.

Requires Neovim 0.13 or later.

> [!WARNING]
> AgentSDK is in beta, and the API will change before 1.0. When it does, the old way keeps working for at least one minor version, as long as your plugin [names the AgentSDK version it was built for](https://agentsdk.olimorris.dev/installation#set-the-version).

## Features

- :electric_plug: Connects to LLMs and agents through one API
- :key: Shares one set of adapters and API keys across plugins
- :ocean: Streams replies into your handlers
- :speech_balloon: Keeps the conversation history
- :wrench: Passes tool calls and permission requests to your plugin
- :test_tube: Tests your plugin with no network or API keys

## Getting started

Everything you need to know about AgentSDK (installation, configuration, and usage) is in the [docs](https://agentsdk.olimorris.dev):

- [Build a plugin](https://agentsdk.olimorris.dev/build/quickstart), if you write plugins
- [Configure adapters](https://agentsdk.olimorris.dev/configure/adapters), if you use a plugin built on AgentSDK
- [Supported providers and agents](https://agentsdk.olimorris.dev/configure/supported), to see what works today

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request. Pull requests that add an adapter are declined.

## License

[MIT](LICENSE)
