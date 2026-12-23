# AgentSDK

The library that connects Neovim plugins to LLMs and agents. These are the terms to use in its code, docs, commits, and pull requests.

## Language

### The project and its people

**AgentSDK**:
This library. Write `AgentSDK.nvim` once, where a page or README introduces it, then "AgentSDK" or "the SDK". The repo is `agentsdk.nvim` and the Lua module is `agentsdk`.
_Avoid_: Agent SDK, Agent-SDK, `agentsdk.nvim` in prose

**Plugin**:
A Neovim plugin built on **AgentSDK**. It owns the UI and decides what every **tool call** does.
_Avoid_: Client, consumer, app

**Plugin author**:
The person who writes a **plugin**.
_Avoid_: Plugin developer, plugin user

**User**:
The person who installs a **plugin** and sets up their **adapters**. The user always picks the **adapter**.
_Avoid_: End user, customer

**Declared version**:
The **AgentSDK** version a **plugin** says it was built for, in `use()`.
_Avoid_: Target version, required version

**Translator**:
Code that gives a **plugin** the API of its older **declared version**, on top of the current one.
_Avoid_: Shim, compatibility layer, polyfill

**Contract**:
The tests that hold **AgentSDK** to the API of one released version. Frozen on release, and removed when support for that version ends.
_Avoid_: Compatibility test, snapshot

### Models and agents

**Model**:
An LLM, such as Claude Opus. A **provider** serves one over HTTP, and an **agent** uses one to do its work. Write "LLM" where a page introduces the idea, then "model".
_Avoid_: AI, using "model" for an **agent**

**Provider**:
A company or server that serves models over HTTP, such as Anthropic, OpenRouter, or Ollama.
_Avoid_: Vendor, except in **vendor adapter**

**API format**:
The shape of the requests and responses a **provider** accepts, such as OpenAI's Chat Completions. Many **providers** share one.
_Avoid_: Protocol, schema, dialect

**Agent**:
A program that runs its own tools and keeps its own **history**, such as Claude Code. It talks to **AgentSDK** over ACP.
_Avoid_: Assistant, bot, using "agent" for a model reached over HTTP

**Subagent**:
An **agent** that another **agent** starts to do part of its work.
_Avoid_: Child agent, task agent

**Transport**:
How **AgentSDK** reaches a model or **agent**: HTTP or ACP.
_Avoid_: Protocol, channel

### Adapters

**Adapter**:
A table that describes how to talk to one **provider** or **agent**. A **plugin** asks for it by name. The **user** picks that name in their config, except for the few **adapters** that need no setup.
_Avoid_: Driver, connector

**Built-in adapter**:
An **adapter** that **AgentSDK** ships, one for each **API format** and one for ACP.
_Avoid_: Default adapter, preset

**Base**:
The **adapter** that an **extension** starts from.
_Avoid_: Parent, template

**Extension**:
An **adapter** that names a **base** and changes parts of it. It can live in the **user's** config, in its own **plugin**, or in **AgentSDK** when it needs code, as GitHub Copilot does.
_Avoid_: Preset, custom provider

**Complete adapter**:
An **adapter** with no **base**, which supplies everything itself.
_Avoid_: Standalone adapter, raw adapter

**Third-party adapter**:
An **extension** or **complete adapter** published outside this repo.
_Avoid_: Community adapter, external adapter

**Vendor adapter**:
A **built-in adapter** for one **provider** rather than an **API format**. **AgentSDK** has none and accepts none.

**Test adapter**:
The **adapter** that replays scripted **replies**, so a **plugin's** tests need no network.
_Avoid_: Mock adapter, fake adapter

**Parameters**:
The settings an **adapter** sends with a **prompt**, such as the model. The same keys work on both **transports**.
_Avoid_: Model settings, using "options" for what the **user** configures

**Capabilities**:
What an **adapter** says it supports: tools, vision, reasoning, and a list of models.
_Avoid_: Features, supports

**Credential**:
An API key or token that an **adapter** needs. The **user** says where it lives, and a **plugin** doesn't need to handle it.
_Avoid_: Secret, auth

### Sessions

**Session**:
One conversation with a model or **agent**, through one **adapter**.
_Avoid_: Chat, thread

**Connect**:
To get a **session** ready for its first **prompt**: start the **agent** over ACP, or fetch the list of models over HTTP. It happens on the first **prompt**, or earlier if the **plugin** asks.
_Avoid_: Warm up, preload, initialize

**Prompt**:
What a **plugin** sends in a **session**. It ends in exactly one `done` or one `error`.
_Avoid_: Message, query, turn

**Option**:
A setting of a **session** with a list of values to choose from, such as its model, mode, or thought level. A **plugin** can change one between **prompts**. An **agent** supplies its own, and the SDK supplies them over HTTP. Write "session option" where it could be confused with a function's options, and "choice" for one of its values.
_Avoid_: Config option except in ACP's own names, setting, preference

**Reply**:
Everything that comes back for one **prompt**: the text, **reasoning**, **tool calls**, and token counts.
_Avoid_: Completion, answer for the whole reply, response except for an HTTP response

**Reasoning**:
The model's thinking, kept apart from the text of its **reply**.
_Avoid_: Thinking, thoughts, except in a **provider's** own names

**Stopped reply**:
A **reply** that ended early because the **plugin** or the **agent** stopped it. Its field is `data.cancelled`.
_Avoid_: Aborted, killed, interrupted

**Past session**:
A **session** that was kept after it ended and can be resumed. An **agent** keeps its own, and the SDK keeps an HTTP one when the **plugin** asks.
_Avoid_: Saved chat, old session, thread

**Resume**:
To reopen a **past session**, so the next **prompt** carries on from it.
_Avoid_: Load, restore, continue

**Failed prompt**:
A **prompt** that ended in an `error`. It adds only its finished **tool calls** to the **history**, with the **prompt** they belong to.
_Avoid_: Failed request, failed message

**History**:
The messages in a **session** so far. The SDK owns it over HTTP, and the **agent** owns it over ACP.
_Avoid_: Context, transcript, memory

**Title**:
A short name for a **session**, to show the **user**. An **agent** writes its own. Over HTTP, it's the first line of the first **prompt**.
_Avoid_: Name, summary, label

**Context usage**:
How many tokens are in a **session's** context now, and the most it can hold. It isn't a **reply's** `usage`, which counts the tokens one **prompt** spent, added up over its HTTP requests.
_Avoid_: Usage, token usage, token count

**Slash command**:
A command an **agent** offers, such as `/plan`, which the **user** runs by sending it as a **prompt**. The field is `available_commands`, ACP's name for the list.
_Avoid_: Prompt template, action, using "command" alone where it could mean a shell command

### Handlers

**Handler**:
A function that a **plugin** gives a **session**, to be called as a **reply** arrives. **Adapters** have handlers too, so write "adapter handler" where the two could be confused.
_Avoid_: Callback, hook, listener

**Event**:
Something a **handler** is told, with no answer needed, such as `text` or `done`.
_Avoid_: Notification, message

**Request**:
Something a **handler** must answer before the **reply** carries on, such as a **tool call** or **permission request**. Write "HTTP request" for the network kind.
_Avoid_: Question, callback

**Tool call**:
A model or **agent** using a tool. The **plugin** runs its own tools, and an **agent** runs the ones it came with. An **MCP server's** tools are run by the SDK for an **HTTP adapter**, and by the **agent** over ACP.
_Avoid_: Function call, tool use

**MCP server**:
A program that offers tools over the Model Context Protocol. The **user** defines it and chooses which **plugins** get it, though a **plugin** that needs one can ask for it by default.
_Avoid_: MCP tool for the server itself, MCP plugin

**Permission request**:
An **agent** asking the **plugin** before it runs a tool, or the SDK asking before it runs an **MCP server's**.
_Avoid_: Approval, confirmation

**Permission policy**:
The rule a **plugin** uses to answer **permission requests**.
_Avoid_: Allowlist, permission mode

**File request**:
An **agent** asking to read or write a file through the **plugin**.
_Avoid_: File operation

**User event**:
A Neovim `User` autocmd that fires as any **session** runs. A **listener** can watch it but never answer.
_Avoid_: Hook, global handler

**Listener**:
An autocmd that watches **User events**.
_Avoid_: Handler, observer
