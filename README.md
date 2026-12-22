<!-- panvimdoc-ignore-start -->
<p align="center">
<picture>
<source media="(prefers-color-scheme: dark)" srcset="doc/images/banner-dark.png" />
<img src="doc/images/banner-light.png" alt="AgentSDK.nvim. The SDK for connecting Neovim plugins to LLMs and agents, over HTTP and ACP" />
</picture>
</p>

<!-- panvimdoc-ignore-end -->

Every Neovim plugin that talks to an LLM writes its own HTTP client, stream parser, history, and credential handling. Its users then set up their API keys again, once per plugin.

AgentSDK.nvim does that work once. It's an SDK enabling you to connect Neovim plugins to LLMs and agents via HTTP and [ACP](https://agentclientprotocol.com). Like [plenary.nvim](https://github.com/nvim-lua/plenary.nvim) was for early Neovim plugin devs.

> [!WARNING]
> AgentSDK is in beta, and the API may change.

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
