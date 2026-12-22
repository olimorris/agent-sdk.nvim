# Integrating AgentSDK into a plugin

You're adding AgentSDK to a Neovim plugin so it can talk to LLMs and agents. The SDK is the connection layer: it owns adapters, credentials, history and the transport. The plugin owns everything else, including every buffer and window, the prompts it sends, and what it does with the replies.

Use only the API in the [Reference](#reference). When the plugin needs something the reference doesn't cover, stop and tell the user what's missing, rather than reaching into the SDK's internals. The [glossary](GLOSSARY.md) defines the terms used here.

## Steps

### 1. Map the conversations

A **conversation** is one session's worth of back-and-forth with a model: what starts it, where the reply is shown, what the user can do next, and what ends it. One float answering questions about a hunk is a conversation. A one-shot pass that parses a reply into data is another.

Read the plugin and list every feature that talks, or will talk, to a model. For each, write down its conversation:

- What starts it
- Where the reply goes, and whether it streams or must arrive whole (because the plugin parses it)
- Whether the user can ask a follow-up, or stop a reply
- What ends it

Done when every feature that talks to a model maps to a conversation with all four answered.

### 2. Add the user's config

Add one `adapter` option to the plugin's setup. It takes the adapter's name as a string, or a table with a name and a model:

```lua
require("your_plugin").setup({ adapter = "claude" })
require("your_plugin").setup({ adapter = { name = "claude", model = "claude-opus-5" } })
```

The name is the one the user gave the adapter in `agentsdk.setup()`. API keys, URLs and adapter definitions live there, so the plugin's own config holds only the name and the model. `sdk.adapter()` takes only the name, so the plugin unpacks the table itself. If conversations need different adapters, give each its own option with the same shape.

In the plugin's README, show the user both forms and link to AgentSDK for setting up adapters.

Done when setup accepts both forms, and the plugin's config holds nothing about credentials or providers.

### 3. Start each conversation

When a conversation starts:

1. Resolve the adapter with `sdk.adapter(name)`. If it returns `nil, err`, show `err` with `vim.notify` at `ERROR` and stop
2. If the user set a model, check it with `adapter:has_model(model)` and warn if it returns `false`. Pass it to `sdk.session()` as `model`
3. Turn off features the adapter can't support, using `adapter.capabilities`. `capabilities.reasoning` says whether the adapter can deliver reasoning, not whether the current model reasons
4. Start a session with `sdk.session()`, with the session's handlers in `on`, and the conversation's tools in `tools` if the model needs to call any

Resolve the adapter when the conversation starts rather than in the plugin's setup, as the user may call `agentsdk.setup()` after the plugin's.

Every session needs `text`, `done` and `error` handlers. The `error` handler skips events where `data.cancelled` is `true`, because the plugin stopped that reply itself.

If the adapter can be ACP (any adapter can be, as the user picks it), the session also needs a **permission policy**: an `on.request.permission` handler that decides by `data.tool_call.kind`. Work out the policy from the conversation's purpose. A reviewer reads and searches, so it allows `read` and `search` and rejects everything else. When the policy is a list of kinds to allow, use `sdk.permissions.allow({ "read", "search" })` as the handler: it allows those kinds once and rejects the rest once. A hand-written handler must call `data.respond()` on every path.

Done when every conversation from step 1 starts this way, and every session has `text`, `done`, `error` and `request.permission` handlers.

### 4. Prompt

- Send prompts with `session:prompt()`, or `session:ask()` inside a `vim.async` task when the code reads better top to bottom
- Use `stream = false` for conversations that parse the reply
- Keep the task `session:prompt()` returns, and close it from the conversation's stop action
- Send one prompt at a time per session. Disable the plugin's "send" action until `done` or `error` arrives

Done when every conversation from step 1 sends its prompts this way, and every one the user can stop is wired to close the task.

### 5. Close each conversation

Call `session:close()` wherever a conversation ends: its window closes, its command finishes, or the plugin tears down.

Done when every `sdk.session()` call has a matching `session:close()` on every path that ends the conversation.

### 6. Test

Write tests with the test adapter, added through `agentsdk.setup()` as a user would. For each conversation, cover:

- A reply that streams and ends in `done`
- A reply that ends in `error`
- For each permission policy, one permission request the policy allows and one it rejects, checked through `scripted.responses`
- For each conversation with tools, that `scripted.requests[1].tools` holds them, and a scripted `tool_call` the plugin answers

Done when the tests pass with no network access and no API keys set.

Tests should follow CodeCompanion's implementation, where actual output is captured and passed through the adapter.

## Reference

### Adapters

`sdk.adapter(name)` returns the user's adapter, or `nil, err`.

| Field | |
| --- | --- |
| `adapter.name` | The user's name for it |
| `adapter.type` | `"http"` or `"acp"` |
| `adapter.capabilities` | Read-only. `tools`, `vision`, `reasoning` (booleans) and `models` (a list) |
| `adapter:has_model(model)` | `false` only when the adapter knows its models and `model` isn't one of them |

`capabilities.reasoning` is `true` when the adapter can deliver reasoning to the `reasoning` handler, though the current model may send none. It's `false` on `openai`, as Chat Completions has no standard field for reasoning, unless an extension reads a provider's own field and sets `opts.reasoning = true`. `capabilities.tools` is `false` on an ACP agent until the first prompt has started it, then `true` if the agent can call the plugin's tools.

`capabilities.models` is empty until the SDK knows the models: for an ACP agent, until a session has started. An HTTP adapter lists the models in its config. `openai`, and adapters extending it without their own `models`, replace that list with the endpoint's models on a session's first prompt, and keep it if the request fails. The new list lands on the adapter object passed to `sdk.session()`.

### Sessions

```lua
local session = sdk.session({
  adapter = adapter, -- from sdk.adapter()
  mode = "plan", -- optional, ACP agents only
  model = "claude-opus-5", -- optional, nil keeps the user's default
  on = { ... }, -- handlers for every prompt in the session
  save = true, -- optional, saves an HTTP session so it can be resumed. An ACP agent saves its own
  system_prompt = "...", -- optional
  thought_level = "high", -- optional: mode, model and thought_level map to every adapter, see doc/configure/parameters.mdx
  tools = { ... }, -- optional, see Tools
})
```

`sdk.session()` returns straight away. Nothing is sent until the first prompt.

| Call | |
| --- | --- |
| `session:prompt(opts)` | Sends a prompt and returns a `vim.async` task. Closing the task stops the reply |
| `session:ask(opts)` | The same, inside a `vim.async` task. Returns `reply, err` |
| `session:resume(opts)` | Reopens a past session and returns a `vim.async` task. Only in a session that hasn't started. See [Past sessions](#past-sessions) |
| `session:close()` | Stops any reply in progress and ends the session. For ACP, stops the agent's process |
| `session.id`, `session.adapter`, `session.model`, `session.closed` | Read-only. The same `id` that User events carry, the adapter, the model asked for (or `nil`), and whether the session is closed |
| `session.messages` | The history, read-only. On ACP, a record of what the SDK saw |
| `session.tools` | The session's tools, read-only |
| `session:set_messages(messages)` | Replaces the history and returns `true`. On ACP, changes nothing and returns `false, err` |

`opts`:

- `content`: the prompt, as a string or a list of blocks like `{ type = "text", text = "..." }`. Required
- `stream`: `false` delivers every event in one burst once the reply is complete. A reply with a tool call arrives as one burst up to the tool call, and another once the call is answered. Defaults to `true`
- `on`: handlers for this prompt only. Each replaces the session's handler for the same event or request

### Past sessions

`sdk.past_sessions(adapter)`, inside a `vim.async` task, lists the past sessions from Neovim's current directory: on HTTP the ones started with `save = true`, on ACP the ones the agent kept. Each has an `id`, and a `title` and `updated_at` (ISO 8601) that can be `nil`. It returns `nil, err` for an agent that can't list them.

`session:resume({ id = id, on = { ... } })` reopens one in a new session. The old conversation arrives in the plugin's handlers in order: `on.prompt` for each of the user's prompts, then `on.text`, `on.reasoning`, `on.request.tool_call` and `on.tool_update` for the agent's side. It ends in one `on.done` with the last reply, or one `on.error` with no `prompt` or `retry`. The next `session:prompt()` carries on from it. Replayed tool calls have `needs_result = false` on both transports, so a handler that checks it never runs a tool twice. Pass `save = true` and the same `tools` to the new session too.

Saving writes the whole conversation, including what tools read, to `stdpath("data") .. "/agentsdk/sessions"`, unencrypted. Turn it on only for conversations the user can resume, and say so in the plugin's README.

### Tools

`tools` lists the tools the model can call, sent with every request in the session:

```lua
tools = {
  {
    name = "read_file",
    description = "Read a file from the user's project, including unsaved changes",
    parameters = {
      type = "object",
      properties = { path = { type = "string" } },
      required = { "path" },
    },
  },
}
```

- `name`: letters, digits, `_` and `-`, starting with a letter or `_`, at most 64 long, unique in the list
- `description`: what the tool does and when to use it
- `parameters`: optional, a JSON Schema with `type = "object"`

`sdk.session()` raises an error when a tool breaks these rules. The SDK translates the tools into each provider's format. Claude Code and Codex can call them alongside their own tools, and an agent that can't ignores them, so always pass them. An adapter whose `capabilities.tools` is `false` doesn't send them.

### Events

Events tell the plugin something and ask nothing of it.

| Handler | Payload |
| --- | --- |
| `on.prompt` | `data.prompt`, a prompt from a past session. Only while a session resumes |
| `on.text` | `data.text`, a piece of the answer |
| `on.reasoning` | `data.text`, a piece of the reasoning |
| `on.usage` | `data.input_tokens` (all the tokens sent, cached or not), `data.output_tokens`. Also `data.cache_read_input_tokens` and `data.cache_creation_input_tokens`, which are part of `data.input_tokens`, each `nil` when the provider or agent doesn't report it. Gemini never reports cache writes |
| `on.tool_update` | `data.id`, `data.status` (`pending`, `in_progress`, `completed`, `failed`), `data.output`. On ACP, also `name`, `title`, `kind`, `content`, `locations`, `arguments`, `meta` and `parent_id`. On HTTP, sent when the plugin answers the call |
| `on.done` | The reply: `reply.text`, `reply.reasoning`, `reply.tool_calls`, `reply.usage` |
| `on.error` | `data.message`, `data.cancelled`, `data.prompt`, `data.retry` |

### Requests

Requests ask the plugin for something. The reply waits until the handler answers.

| Handler | Payload |
| --- | --- |
| `on.request.tool_call` | `data.id`, `data.name`, `data.arguments`, `data.needs_result`, `data.respond(content)`, `data.fail(message)`. On ACP, `data.name` is the agent's own name for the tool, or `nil` if it sends none. Also `data.title`, `data.kind`, `data.status`, and `data.meta` for the agent's own extras. `data.parent_id` names the call that started a subagent's call |
| `on.request.permission` | `request.tool_call`, `data.options` (each with `id`, `name`, `kind`), `data.respond(option_id)` |

```lua
on = {
  prompt = function(data) end,
  text = function(data) end,
  done = function(data) end,
  error = function(data) end,
  request = {
    tool_call = function(data) end,
    permission = function(data) end,
    read_file = function(data) end,
    write_file = function(data) end,
  },
}
```

`on.request.read_file` and `on.request.write_file` let an ACP agent read and write files through the plugin. `read_file` gets `data.path`, `data.line` and `data.limit`, and answers with `data.respond(text)` or `data.fail(err)`. `write_file` gets `data.path` and `data.content`, and answers with `data.respond()` or `data.fail(err)`. HTTP adapters never send them, so the fields keep ACP's names.

`tool_call.kind` and `option.kind` use ACP's values: tool kinds `read`, `edit`, `delete`, `move`, `search`, `execute`, `think`, `fetch`, `other`; option kinds `allow_once`, `allow_always`, `reject_once`, `reject_always`.

### Rules

- Handlers run on the main loop, so they can write to buffers and windows directly
- A handler that throws is reported as a Neovim error, and the reply carries on. When an `on.request` handler throws before it answers, the SDK answers for it: it fails the tool call or file request, or rejects the permission request. The model or agent never sees the Lua error, and a later answer is ignored. A handler that never answers leaves the reply hanging
- Every prompt ends with exactly one `done` or one `error`
- Stopping a reply ends the prompt with an `error` whose `cancelled` is `true`
- A prompt that ends in `error` keeps its finished tool calls in the history, along with the prompt, and drops the unfinished reply. If no tool call finished, it adds nothing. `data.retry` holds the `content` to pass to `session:prompt()` to try again, and `data.prompt` holds the original prompt, to return to the user
- Calling `session:prompt()`, `session:ask()`, `session:resume()` or `session:set_messages()` while a reply is in progress raises an error
- An `on.request.permission` handler must call `data.respond()`. The agent waits until it does. `data.respond(nil)` cancels
- Without an `on.request.permission` handler, the SDK picks the agent's reject option, or cancels the request when the agent offers none
- An `on.request.tool_call` handler must call `data.respond()` or `data.fail()` when `data.needs_result` is `true`. The prompt carries on once every call is answered, and ends in one `done`. Without one, the SDK fails every call
- The SDK tells an ACP agent the editor can read or write files only when the session's `on` has `on.request.read_file` or `on.request.write_file`. A handler passed to `session:prompt()` replaces the session's, but on its own doesn't tell the agent
- A `read_file` or `write_file` handler must call `data.respond()` or `data.fail()`. A request still unanswered when the prompt ends or is stopped gets an error, and a later answer is ignored
- The SDK closes every open session on `VimLeavePre`

### HTTP and ACP

The plugin's code is the same for both, except:

- An ACP agent keeps its own history. `session.messages` is a record of the prompts, text, reasoning and tool calls the SDK saw, and is never sent back to the agent. `session:set_messages()` changes nothing and returns `false, err`
- An ACP agent keeps its own past sessions and ignores `save`. On HTTP, the SDK keeps the ones started with `save = true`
- On ACP, `system_prompt` is added to the agent's own instructions. On HTTP, it is the whole system prompt
- A call to one of the session's `tools` has `needs_result = true` and the plugin owes a result, on HTTP and on an agent that can call them. The agent doesn't ask the plugin for permission to call them. An agent also runs its own tools: those calls have `needs_result = false`, and `data.respond()` and `data.fail()` do nothing
- An ACP agent reads files, writes files and runs commands itself, behind permission requests. It sees unsaved changes only when the plugin supplies `on.request.read_file`, and writes through Neovim only when it supplies `on.request.write_file`. It never runs commands through Neovim
- Only an ACP agent sets a tool call's `parent_id`, the `id` of the call that started the subagent making it. It is `nil` on HTTP, which has no subagents, and on agents that don't report them
- An agent can leave reasoning out of `usage.output_tokens`, as Gemini CLI does. HTTP adapters include it
- The SDK starts an ACP agent's process on the first prompt, so the first reply is slower
- If an ACP agent's process exits, the agent's history goes with it. The prompt in progress ends in an `error`, and so does every later prompt in that session. Start a new session to carry on

### Test adapter

```lua
local scripted = require("agentsdk.test").adapter({
  type = "acp", -- optional, defaults to "http"
  replies = {
    -- one list of events per request, each ending in done or error
    -- a reply with a tool call is followed by a second request once the call is answered
    {
      { type = "text", text = "Hello" },
      { type = "done" },
    },
  },
})

require("agentsdk").setup({ adapters = { scripted = scripted } })
```

A `permission_request` event in a script reaches the plugin's `on.request.permission` handler. It takes `tool_call` and `options` as in [Requests](#requests). `scripted.responses` lists the option ids the plugin's handlers responded with, in order, with `vim.NIL` for a cancel. A script can also hold `reasoning`, `usage`, `tool_call`, `tool_update`, `read_file` and `write_file` events. `past_sessions` scripts what `sdk.past_sessions()` returns, and `session:resume()` replays the next entry in `replies`, which can hold `prompt` events. The two file events need their own `respond` and `fail` functions in the script.
