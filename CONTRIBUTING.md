# Contributing

> [!IMPORTANT]
> We don't accept pull requests that add an adapter. To support another provider or agent, [extend a built-in adapter](https://agentsdk.olimorris.dev/configure/adapters#extending-an-adapter) in your config, or [publish an adapter](https://agentsdk.olimorris.dev/configure/custom-adapters) as its own plugin.

## Set up

You need Neovim 0.13 or later, plus a tool for each kind of change:

| Tool | For |
| --- | --- |
| `git` and `make` | Running the tests. The first run clones [mini.nvim](https://github.com/echasnovski/mini.nvim) into `deps/` |
| [StyLua](https://github.com/JohnnyMorganz/StyLua) | Formatting Lua |
| [Vale](https://vale.sh) | Linting the docs. The first run downloads its Microsoft style |
| [Mintlify's `mint`](https://www.npmjs.com/package/mint) | Previewing the docs site |
| [Pandoc](https://pandoc.org) | Generating the vimdoc |

| Command | What it does |
| --- | --- |
| `make test` | Runs every test |
| `make test_file FILE=tests/test_session.lua` | Runs one test file |
| `make format` | Formats `lua/` and `tests/` |
| `make lint` | Checks docblocks, param order and function signatures |
| `make lint_docs` | Lints `README.md` and the docs site's pages |
| `make docs` | Serves the docs site locally |
| `make vimdoc` | Generates `doc/agentsdk.txt`, the `:help` pages, from the docs site's reference and configuration pages. `SKIP` in `scripts/panvimdoc-mdx.lua` lists what's left out. Run before a release, not in each pull request, as two that both change it conflict |

The tests need no API keys or agents.

## Where things live

| Path | What's there |
| --- | --- |
| `lua/agentsdk/init.lua` | What the user calls, `setup()`, and what a plugin starts from, `use()` |
| `lua/agentsdk/plugin.lua` | The API a plugin gets from `use()` |
| `lua/agentsdk/version.lua` | The SDK's version, and the oldest one a plugin can be built for |
| `lua/agentsdk/session.lua` | Sessions, prompts, handlers, and history |
| `lua/agentsdk/http/` | The HTTP transport |
| `lua/agentsdk/acp/` | The ACP transport |
| `lua/agentsdk/adapters/` | The built-in adapters, and how a user's config resolves to one |
| `lua/agentsdk/extensions/` | Extensions that ship with AgentSDK, like GitHub Copilot |
| `lua/agentsdk/test.lua` | The scripted test adapter that plugin authors use |
| `tests/` | The tests. `fake_http.lua` and `fake_acp.lua` stand in for curl and an agent |
| `doc/**/*.mdx` | The docs site |
| `doc/agentsdk.txt` | The vimdoc. Generated, so edit the docs site's pages instead |
| `doc/GLOSSARY.md` | The terms to use in code, docs, and pull requests |
| `doc/DESIGN.md` | How the SDK is designed |
| `doc/adr/` | Why it's designed that way. `python3 doc/adr/adr.py find <path>` lists the decisions behind a file |

## Before you change something

Suggest a new feature in [Discussions](https://github.com/olimorris/agentsdk.nvim/discussions/new?category=ideas) before you build it. Issues are for bugs.

[AGENTS.md](AGENTS.md) holds the rules for people and coding agents alike. The three that decide most reviews:

- **HTTP and ACP are interchangeable.** A plugin's code must work unchanged on either ([ADR 0003](doc/adr/0003-one-session-api-for-http-and-acp.md))
- **No new adapters.** The SDK ships one adapter per API format, and every other provider extends one of them. If an extension can't do what you need, a pull request that makes the base adapter more extensible is welcome ([ADR 0026](doc/adr/0026-one-adapter-per-api-format-plus-extensions.md))
- **One term per concept.** Code, docs, and pull requests use the terms in the [glossary](doc/GLOSSARY.md)

## Open a pull request

1. Add a test for new behaviour
2. Update the docs in the same pull request when the public API changes, in `doc/reference/`, and in `doc/transports.mdx` when HTTP and ACP differ
3. Run `make format`, `make lint` and `make test`. GitHub Actions checks all three
4. Run `make lint_docs` if you edited the docs, until it reports 0 errors and 0 warnings
5. If it breaks the API, keep the old way working through a translator, with a warning ([ADR 0034](doc/adr/0034-plugins-name-the-version-they-were-built-for.md))
6. Title it like the existing commits: `feat: ...`, `fix: ...`, `docs: ...` or `test: ...`
7. Fill in the pull request template, including how you used AI. If a coding agent opens the pull request, tell it to use `.github/pull_request_template.md`
