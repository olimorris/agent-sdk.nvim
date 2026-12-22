---
date: 2026-11-19
topics: ["tools", "adapters"]
paths: ["lua/agentsdk/adapters/tools.lua", "lua/agentsdk/session.lua", "lua/agentsdk/adapters/http/**"]
amended_by: [31]
---
# Tools are defined once, in the format the APIs share

A plugin gives the model its tools in the session's `tools`, as a list of `{ name, description, parameters }`, where `parameters` is a JSON Schema object. Every API we support takes the same three things and only names or nests them differently: Anthropic calls the schema `input_schema`, Chat Completions nests the tool under `function`, Responses keeps it flat, and Gemini's Interactions API keeps it flat like Responses, without the `additionalProperties` and `strict` keys its schema doesn't take. Each adapter's `build_tools` moves the fields with `tools.translate()`, and the schema itself is sent unchanged apart from those keys for Gemini. It's the same shape MCP uses, so tools from an MCP server map across too.

## Considered options

- **OpenAI's Chat Completions format, as CodeCompanion uses:** rejected. The `type = "function"` wrapper says nothing to a plugin author, and every other API has to unwrap it
- **Our own schema language, converted to each API's:** rejected. Plugin authors already know JSON Schema, and any conversion loses what the target can't express
- **Gemini's `functionDeclarations` with `parametersJsonSchema`:** dropped. That's the older `generateContent` API. The Gemini adapter uses the Interactions API, whose flat function tool takes JSON Schema in `parameters`
- **Tools per prompt:** rejected for now. Anthropic refuses a request whose history holds tool calls but which defines no tools, so dropping a tool mid-session can break the next prompt

## Consequences

- `sdk.session()` raises on a tool that any API would reject: a name outside `^[a-zA-Z_][a-zA-Z0-9_-]{0,63}$`, a duplicate name, no description, or `parameters` without `type = "object"`. A plugin finds the mistake when it starts a session, not from a provider's 400
- Provider extras like OpenAI's `strict` or Anthropic's `cache_control` aren't in the format. An adapter that wants them overrides `build_tools`
- An empty `properties` table is sent as `{}`, not `[]`, as Lua can't tell them apart
- An agent that can't take a plugin's tools ignores them, so a plugin passes `tools` whatever the adapter. The rest can call them ([0031](0031-an-agent-calls-a-plugins-tools-through-mcp-over-acp.md))
