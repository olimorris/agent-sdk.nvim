# Changelog

## [0.2.3](https://github.com/olimorris/agentsdk.nvim/compare/v0.2.2...v0.2.3) (2026-12-25)


### Bug Fixes

* force an agent that ignores SIGTERM to quit when its session closes ([#125](https://github.com/olimorris/agentsdk.nvim/issues/125)) ([92bc8e7](https://github.com/olimorris/agentsdk.nvim/commit/92bc8e723d7cc504616b96e819bfd1f4c968cc06))
* keep a handler's changes to a tool call out of the history ([#128](https://github.com/olimorris/agentsdk.nvim/issues/128)) ([181d158](https://github.com/olimorris/agentsdk.nvim/commit/181d1581121ffc1502bb9d9a8decbe107da79dda))
* send an MCP server the arguments the model wrote ([#131](https://github.com/olimorris/agentsdk.nvim/issues/131)) ([5cdbf16](https://github.com/olimorris/agentsdk.nvim/commit/5cdbf160e5f0948bdac1c127fce7dc9c30a1719a))

## [0.2.2](https://github.com/olimorris/agentsdk.nvim/compare/v0.2.1...v0.2.2) (2026-12-24)


### Bug Fixes

* fix file, saved session and MCP server cleanup bugs ([#121](https://github.com/olimorris/agentsdk.nvim/issues/121)) ([ebcf37e](https://github.com/olimorris/agentsdk.nvim/commit/ebcf37ef7765419206981538849570203208c941))
* leftover request files, reused credential results and open session files ([#123](https://github.com/olimorris/agentsdk.nvim/issues/123)) ([08501c1](https://github.com/olimorris/agentsdk.nvim/commit/08501c1a5097b5f2a0b552497623d90f6db88fd1))

## [0.2.1](https://github.com/olimorris/agentsdk.nvim/compare/v0.2.0...v0.2.1) (2026-12-23)


### Bug Fixes

* keep credentials in parameters out of the log ([#116](https://github.com/olimorris/agentsdk.nvim/issues/116)) ([0627c5c](https://github.com/olimorris/agentsdk.nvim/commit/0627c5c8949a851253167859890bcfb84b520f6f))

## [0.2.0](https://github.com/olimorris/agentsdk.nvim/compare/v0.1.0...v0.2.0) (2026-12-23)


### Features

* let built-in adapters and Copilot work with no setup ([#103](https://github.com/olimorris/agentsdk.nvim/issues/103)) ([c414773](https://github.com/olimorris/agentsdk.nvim/commit/c414773ad03bf0a5f61f3e8a0fb446dd93f44395))
* let plugins connect a session before the first prompt ([#97](https://github.com/olimorris/agentsdk.nvim/issues/97)) ([9a2cdae](https://github.com/olimorris/agentsdk.nvim/commit/9a2cdaee83d9b8f3da5fa28ae122c44444e830db))
* let plugins list the adapters a user can pick ([#104](https://github.com/olimorris/agentsdk.nvim/issues/104)) ([aef3b15](https://github.com/olimorris/agentsdk.nvim/commit/aef3b151be4f5becf4a0fba4844ada966973f4c2))
* let plugins read and change a session's options ([#99](https://github.com/olimorris/agentsdk.nvim/issues/99)) ([67dc970](https://github.com/olimorris/agentsdk.nvim/commit/67dc970194e7d46d779fea19b203f3105682ca21))
* tell plugins an agent's slash commands, title and context usage ([#102](https://github.com/olimorris/agentsdk.nvim/issues/102)) ([8638960](https://github.com/olimorris/agentsdk.nvim/commit/863896093dfe06b542b62b0b25ecbef83cfc39bf))


### Bug Fixes

* answer permission requests left open when a prompt ends ([#94](https://github.com/olimorris/agentsdk.nvim/issues/94)) ([f6b1d3f](https://github.com/olimorris/agentsdk.nvim/commit/f6b1d3f9604ee183fe0e45014b9bc13e389ac42c))
* fill in credentials inside an agent's MCP servers ([#107](https://github.com/olimorris/agentsdk.nvim/issues/107)) ([d4be3ee](https://github.com/olimorris/agentsdk.nvim/commit/d4be3eeb7ebf8751f1618e017389dd1b8ef90d28))
* keep API keys in URLs out of the debug log ([#93](https://github.com/olimorris/agentsdk.nvim/issues/93)) ([795544d](https://github.com/olimorris/agentsdk.nvim/commit/795544dbb044402501faa708c247583718bf2c38))
* keep credentials in an agent's command out of the log ([#106](https://github.com/olimorris/agentsdk.nvim/issues/106)) ([5079e98](https://github.com/olimorris/agentsdk.nvim/commit/5079e987db3ffef29ba8bcfb479c668bbe2ad1d1))
* keep MCP server credentials out of the ACP log ([#105](https://github.com/olimorris/agentsdk.nvim/issues/105)) ([67c5d06](https://github.com/olimorris/agentsdk.nvim/commit/67c5d068d4bb2fdf612fa23fda169e520f841ce3))
* pass empty environment variables to agents unchanged ([#96](https://github.com/olimorris/agentsdk.nvim/issues/96)) ([4d30960](https://github.com/olimorris/agentsdk.nvim/commit/4d3096069626f65d910770caf7baa1c666cc92b2))
* stop a prompt hanging when reply content is a list ([#92](https://github.com/olimorris/agentsdk.nvim/issues/92)) ([e339eed](https://github.com/olimorris/agentsdk.nvim/commit/e339eed3a855455d9898e0038bd4043f720f2d81))

## 0.1.0 (2026-12-22)


### Features

* version 0.1 ([#86](https://github.com/olimorris/agentsdk.nvim/issues/86)) ([3da3b99](https://github.com/olimorris/agentsdk.nvim/commit/3da3b99959b18127443240226ed9ddc3ad5245c4))
