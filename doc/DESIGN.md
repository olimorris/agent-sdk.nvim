# AgentSDK design

The terms used here are defined in the [glossary](GLOSSARY.md).

Every Neovim plugin that wants to talk to an LLM or an agent has to build its own HTTP adapters, ACP client and credential handling. Users then configure the same API keys and models once per plugin.

AgentSDK is a headless library that does this once. Users configure their adapters in one place, and any plugin built on the SDK can use them by name.

## Status

- Beta. Liable to break, and the README says so
- Built for Oli's plugins first, starting with [bottleneck.nvim](../bottleneck.nvim), then for other plugin authors
- Requires Neovim 0.13 or later because it is built on `vim.async`
- The Lua module is `agentsdk`
- `README.md` introduces the SDK and links to the docs site. Plugin authors hand their coding agent the prompt in `build/quickstart.mdx`, which sends it to the site's `llms.txt`. The `markdown.instructions` in `docs.json` appear at the top of that file, and send it on to the integration checklist
- The reasons behind the decisions in this document are recorded in [adr/](adr/)

## Relationship to CodeCompanion

- A new repo, started from CodeCompanion's adapter code. That layer has been stable for over a year
- CodeCompanion stays as it is until the SDK settles. It then adopts the SDK, with a shim for its existing adapters
- Plugins already reach into CodeCompanion's internals as an unofficial SDK (VectorCode, codecompanion-history and codecompanion-fast-apply use `codecompanion.http`; the `cc-adapter-*` plugins use `codecompanion.adapters`). The SDK gives them a supported API to move to

## The user

- Configures adapters, credentials and models once, in `setup({ adapters = ... })`
- Needs no setup for `anthropic`, `copilot`, `gemini`, `openai` or `openai_responses`, given a Copilot login or an API key in the usual environment variable. Their own config for one of these names replaces the SDK's. `acp` always needs a config, with a command to run ([0039](adr/0039-some-adapters-need-no-setup-and-the-users-config-wins.md))
- Credentials work as in CodeCompanion: environment variables, `cmd:` for password managers, and functions
- Adds third-party adapters in their own setup (`adapters = { vertex = require("vertex-adapter") }`). A plugin never registers an adapter itself
- Builds on a built-in adapter with `base = "name"` in the adapter's table, resolved when a plugin first asks for it. A string (`anthropic = "anthropic"`) uses a built-in adapter unchanged. CodeCompanion's `extend()` is gone

## Plugins

- Get the SDK from `require("agentsdk").use({ plugin, version })`, which raises when the plugin needs a newer SDK. Skipping `use()` or naming no version means the latest API, and so does a version that's no longer supported, with a warning to the user ([0034](adr/0034-plugins-name-the-version-they-were-built-for.md))
- Refer to adapters by name: one the user configured, or one of the five that need no setup. `sdk.adapter(name)` returns the adapter, or `nil, err` with an error the plugin can show the user
- Take the user's choice as one `adapter` option: a name, or `{ name = ..., model = ... }`
- May override the model for a session
- May read an adapter's `name`, `type` (`"http"` or `"acp"`) and capabilities (tools, vision, reasoning, models). Capabilities are read-only
- `capabilities.models` is empty until the SDK knows the models: for an ACP agent, until a session has connected. An HTTP adapter starts with the keys of its `models` map. `openai`'s `handlers.lifecycle.fetch_models` asks the endpoint's `/models` when a session connects, without holding up the prompt, and replaces the session adapter's list with what it gets. A failure keeps the static list and goes only to the debug log. An extension through `base` inherits the fetcher, and setting `models` drops it unless the extension sets its own
- `adapter:has_model(model)` returns `false` only when the adapter knows its models and `model` isn't one of them, so a plugin never warns about a model it can't check yet
- May deep copy an adapter's config and change the copy. They can never change the user's config

## Scope

The SDK is the connection layer only:

- No agent loop. Plugins decide what every tool call does and when to stop. The SDK only sends the plugin's results back
- No UI. Plugins own every buffer and window
- No file access of its own. A plugin can answer an ACP agent's file requests with `on.request.read_file` and `on.request.write_file`, and the SDK only routes them
- No terminals for ACP agents. An agent runs commands in its own shell, behind a permission request

## Sessions

Every adapter is used through a session and `session:prompt()`.

- `sdk.session({ adapter, model, system_prompt, on })` takes the adapter object, not its name, so a plugin can pass a modified deep copy
- `sdk.session()` returns straight away. Nothing is sent until the first prompt, or `session:connect()`
- `session:connect()` connects before the first prompt, for a plugin that shows the models when a chat opens. It returns a task that ends with `true` or `nil, err`, and the only handlers it can run are `on.options`, `on.title`, `on.context_usage` and `on.available_commands`. The first prompt uses the same connection ([0036](adr/0036-a-session-connects-on-its-first-prompt-or-earlier-if-the.md))
- `session.options` lists the session's options once it has connected, and `session:set_option({ id, value })` changes one between prompts. A prompt sent straight after waits for the change. The options are the agent's own on ACP. Over HTTP the SDK lists the model and thought level ([0037](adr/0037-a-sessions-options-can-be-read-and-changed-between-prompts.md))
- Handlers in `on` apply to every prompt in the session. Handlers passed to `session:prompt()` replace the session's handler for that event, for that prompt only
- A prompt is a string, or a list of content blocks (`{ type = "text", text = ... }`)
- `session:prompt()` returns a `vim.async` task. Closing it stops the reply
- One prompt at a time. Calling `session:prompt()` or `session:ask()` while a reply is in progress raises an error
- `session:close()` stops any reply in progress and ends the session
- `session.title`, `session.context_usage` and `session.available_commands` hold what's known about the session, and each has a handler of the same name. An agent sends them at any time. On HTTP the SDK works out the first two, and there are no slash commands ([0038](adr/0038-a-sessions-commands-title-and-context-usage-belong-to-it-not.md))

### HTTP

- The SDK is the only owner of the history
- The plugin sends prompts and tool results. The SDK adds the assistant's reply to the history when the request is done
- Plugins read `session.messages` and change it only with `session:set_messages(...)`
- History is stored in CodeCompanion's provider-neutral message format and converted per adapter on every request
- `save = true` writes the history to disk after each reply, so HTTP sessions can be resumed as an agent's can ([0032](adr/0032-http-and-acp-get-the-same-capabilities-where-its-sensible.md))
- Reasoning is stored as CodeCompanion stores it, with provider data such as Anthropic's or Gemini's signature in `reasoning._data`, and adapters rebuild the provider's blocks from it
- A tool call can carry provider data too: an adapter's `format_calls` puts it in the call's `_data`, such as Gemini's tool call signature. The session keeps it on the history's `tools.calls[i]._data` and never shows it to the plugin in the `tool_call` event or the reply
- Tool call ids must pair up within each request, as some adapters re-mint ids for historical tool calls

### ACP

- The agent owns its history. `session.messages` is a read-only record of what the SDK saw, as in CodeCompanion, and is never sent back to the agent
- `session:set_messages(...)` changes nothing and returns `false, err`. It doesn't raise, so a plugin that was only tested on HTTP keeps working on an agent
- One agent process per session, started on the first prompt or by `session:connect()`. The SDK kills it when the session ends and on `VimLeavePre`
- `sdk.past_sessions(adapter)` lists the past sessions on either transport, and `session:resume({ id })` reopens one, replaying it through the plugin's handlers ([0030](adr/0030-a-past-session-replays-through-the-plugins-handlers.md))
- `system_prompt` is added to the agent's own instructions. On HTTP, it is the whole system prompt
- An agent is never told the editor can run terminals. It's told the editor can read or write text files only when the session's `on` has `on.request.read_file` or `on.request.write_file`, decided once when the agent starts
- `fs/read_text_file` and `fs/write_text_file` go to those handlers with ACP's fields (`path`, `line`, `limit`, `content`), as HTTP has no counterpart. A request still unanswered when the prompt ends or is stopped gets an error, like an unanswered permission request
- Permission requests with no plugin handler are rejected
- `on.request.permission` gives the plugin `request.tool_call`, `data.options` and `data.respond(option_id)`. Option fields are snake_case (`option.id`, not ACP's `optionId`). `data.respond(nil)` cancels
- The agent waits until the handler calls `data.respond()`. A handler that never responds leaves the reply hanging, and the docs say so

## Events

Every adapter emits the same events, so plugins never see provider-specific chunks. Handlers come in two groups.

Events tell the plugin something, and ask nothing of it:

- `on.prompt` (while a past session resumes)
- `on.text`
- `on.reasoning`
- `on.usage`
- `on.tool_update`
- `on.title`, `on.context_usage` and `on.available_commands` (the last on ACP only)
- `on.done`
- `on.error`
- `on.options` (when the session's options are first known, or change)

Requests ask the plugin for something, and the reply waits for its answer. They sit under `on.request`:

- `on.request.tool_call`
- `on.request.permission` (ACP, and MCP servers' tools on HTTP)
- `on.request.read_file` and `on.request.write_file` (ACP)

Every adapter supports `stream = false`. The plugin gets the same events in one burst once the reply is complete, so its code doesn't change between modes. Only a session's title, context usage and slash commands don't wait, as they aren't part of the reply. A reply with a tool call arrives as one burst up to the tool call, and another once the call is answered. Where a provider supports only one mode, the SDK covers the other: it collects a stream into one reply, or sends a complete reply as one burst of events.

A plugin gives the model its tools in the session's `tools`: a list of `{ name, description, parameters }`, with `parameters` a JSON Schema ([0019](adr/0019-tools-are-defined-once-in-the-format-the-apis-share.md)).

- Each API's translation is a function in `lua/agentsdk/adapters/tools.lua`, and an adapter calls `tools.translate()` in `build_tools`. Anthropic, OpenAI Chat Completions, OpenAI Responses and Gemini's Interactions API are there, so the format is proven against the adapters still to come
- The schema is sent unchanged. Gemini takes it in `parameters`, as the Interactions API defines its tools, with `additionalProperties` and `strict` removed as CodeCompanion does
- `sdk.session()` raises on a tool every API wouldn't accept: a bad or duplicate name, no description, or `parameters` that isn't an object schema
- Tools are fixed for the session, as Anthropic refuses a request whose history holds tool calls but which defines no tools
- An ACP agent that supports MCP over ACP can call them too, through an MCP server the SDK answers for. Any other agent ignores `tools` ([0031](adr/0031-an-agent-calls-a-plugins-tools-through-mcp-over-acp.md))

A user's MCP servers add their tools to a session that names them ([0033](adr/0033-users-define-mcp-servers-once-and-choose-which-plugins-get.md)). The SDK runs them over HTTP, and the agent does on ACP. `allowed_tools` run without asking, and the rest go to `on.request.permission`.

Tool calls are passed straight through to the plugin's `on.request.tool_call` handler.

- A prompt isn't done while a tool call is unanswered. The plugin answers on the event with `data.respond(content)` or `data.fail(message)`
- When every call in a reply is answered, the SDK sends the results and the same prompt carries on. The plugin sees one `done`, with the whole answer, as it does on ACP
- The SDK pairs the ids, so the history never holds a tool call without its result
- A request handler that never answers leaves the reply hanging. With no `tool_call` handler, the SDK fails the call. With no `permission` handler, it rejects the request
- When a request handler raises before it answers, the SDK answers for it. It fails a tool call or file request, and rejects a permission request. The model or agent gets a generic message, never the Lua error
- On ACP the agent runs its own tools itself, so for those `data.respond` and `data.fail` do nothing

- Every handler receives one table, `data` (`data.text`, `data.message`), so every handler has the same shape
- Handlers run on the main loop, so they can write to buffers and windows directly
- Every prompt ends with exactly one `done` or one `error`
- `done` receives the whole reply: `reply.text`, `reply.reasoning` and `reply.usage`. `done` always means a reply was added to the history
- Stopping a reply ends the prompt with an `error` whose `data.cancelled` is `true`
- A prompt that ends in `error` keeps its finished tool calls in the history, along with the prompt, and drops the unfinished reply. If no tool call finished, it adds nothing. `data.retry` holds the `content` to pass to `session:prompt()` to try again, and `data.prompt` holds the original prompt, to return to the user ([0025](adr/0025-a-failed-prompt-keeps-its-finished-tool-calls.md))
- Tool calls carry `needs_result`. It is `true` for the plugin's tools, where the plugin owes a result, and `false` for an agent's own, which the agent runs itself
- `reply.tool_calls` lists every tool call in the prompt, and `reply.usage` adds up every request the prompt made

## Async

- Built on `vim.async`
- Handlers are the base API
- A coroutine wrapper lets a plugin write `local reply, err = session:ask(...)`. It returns `reply, err` rather than raising like `vim.async.await`, as that reads better at the call site
- The session's handlers still run during `session:ask()`, so a buffer can stream while the task waits. Closing the task stops the reply

## Adapters

- Port CodeCompanion's clients and adapters, keeping its structure and names, and drop what the SDK doesn't need ([0027](adr/0027-transports-and-adapters-port-codecompanion.md)). The HTTP client is the exception
- The HTTP client sends a request in `lua/agentsdk/http/sender.lua` and turns its response into events in `lua/agentsdk/http/response_reader.lua`. The sender alone creates and deletes a request's temporary files ([0041](adr/0041-the-http-client-sends-a-request-and-reads-its-response-in.md))
- The ACP client follows CodeCompanion's flow with leaner code and its own names, except for how it runs the agent's process and speaks JSON-RPC. It shares that code with the MCP client, in `lua/agentsdk/utils/json_rpc.lua` ([0042](adr/0042-acp-and-mcp-share-one-module-for-talking-to-a-child-process.md)). Each file's header names the CodeCompanion file it came from
- HTTP adapters use CodeCompanion's nested handlers (`lifecycle`, `request`, `response`, `tools`). Built-ins ship no `schema`: a default `model`, a `models` map with per-model flags, and plain `parameters`. A user can still add a `schema`
- One adapter per API format, and every other provider extends one ([0026](adr/0026-one-adapter-per-api-format-plus-extensions.md))
- Each API's mapping from the shared parameters (`mode`, `model`, `thought_level`) to its own fields is a data file in `lua/agentsdk/adapters/parameters/`, with a link to the vendor's docs for every field. An adapter calls `parameters.translate()` in `build_parameters`, and a new API format adds a file there
- HTTP: Anthropic, OpenAI Chat Completions, OpenAI Responses and Gemini (its Interactions API) are built. Copilot is built as a shipped extension of `openai` in `lua/agentsdk/extensions/copilot.lua`, which hands the format work to the `openai` and `openai_responses` handlers, picking one per request in `setup`
- ACP: one `acp` adapter in CodeCompanion's ACP adapter shape (`commands`, `defaults`, `handlers`). Agents like Claude Code are the user's config extending it, with a Configure page each ([0017](adr/0017-one-acp-adapter.md)). The `initialize` params live in `initialize`, which CodeCompanion calls `parameters`
- The SDK calls `authenticate` only with the user's `defaults.auth_method`. Otherwise the agent signs in with what it has, and a refused session lists its auth methods
- The user sets an agent's session options (`mode`, `model`, `thought_level`) in `parameters`, by category, the same key HTTP adapters use ([0016](adr/0016-parameters-are-shared-by-http-and-acp.md)). `defaults.session_config_options` still works. The SDK sets none. A value the agent doesn't offer ends the prompt in an error
- The session's model goes through the agent's `model` option
- `system_prompt` is sent only to an agent that advertises `systemPrompt`, as CodeCompanion does

## Async

- Nothing in the SDK blocks Neovim. Subprocesses, file reads and writes, HTTP requests and timeouts run inside `vim.async` tasks, through `lua/agentsdk/utils/async.lua` ([0004](adr/0004-built-on-vim-async.md))
- Closing a prompt's task closes what it's waiting on: the curl job, the agent request, or a `cmd:` credential's process

## Testing

The SDK ships a public test adapter that replays a scripted stream of events, so plugin authors can test without API keys or network calls.

- `require("agentsdk.test").adapter({ replies = ... })`. Each entry in `replies` is the reply to one request. A prompt whose reply has a tool call makes a second request once the call is answered
- Each reply ends with an explicit `done` or `error`, so a test can script either
- `type = "acp"` scripts an agent: permission requests, and `session:set_messages()` returning `false, err`
- `scripted.responses` lists the option ids the plugin's permission handlers responded with
- Tests add the test adapter through `agentsdk.setup()`, standing in for the user

## Open

- Handler naming and sections
- When CodeCompanion moves onto the SDK, and what its shim looks like
- Moving the plugins that use `codecompanion.http` and `codecompanion.adapters` to the SDK

## Further ahead

Ideas only. Not designed yet.

- **Skills:** users define skills, and plugin authors can ship skills with their plugin. How they are included in a request is still to work out. Skills plus curated tool definitions would let a plugin author ship a well-tuned plugin
- **Agent cards:** like a model card, every plugin built on the SDK publishes one. It states the tools it runs on the user's machine and the risk of each
- **Safety:** the SDK makes it easy for a plugin to have an agent run tools on the user's machine. A malicious plugin could use that to take control of it. Agent cards are one part of the answer, and this needs a lot of care

## Next step

Built: the adapter registry, sessions, events, requests, the test adapter, the HTTP transport, the Anthropic, OpenAI and Gemini adapters, the ACP transport and the `acp` adapter. A demo plugin lives in [agent-sdk-demo.nvim](../../agent-sdk-demo.nvim).

1. Try the demo plugin against Claude Code, and change what feels wrong
2. Build bottleneck.nvim on it
