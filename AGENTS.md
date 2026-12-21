# AGENTS.md

## Golden rule: HTTP and ACP are interchangeable

A plugin's code must work unchanged whether the user picks an HTTP adapter or an ACP agent. Before adding or renaming any event, reply or session field, check what the other transport emits for the same thing and use that name, even where ACP's spec or the provider's API names it differently. Only a field with no counterpart on the other side keeps its spec name. The reasoning is in [ADR 0003](doc/adr/0003-one-session-api-for-http-and-acp.md), and the remaining differences are listed in `doc/INTEGRATING.md`.

## No vendor adapters

The SDK ships one adapter per API format, never one per vendor, and a vendor that needs built-in support, like Copilot, gets an `extend()` extension in `agent_sdk.extensions`. If an extension can't reach what it needs, make the base adapter more extensible instead. See [ADR 0015](doc/adr/0015-one-adapter-per-api-format.md).

## Docs pass Vale

After editing `README.md` or any page in `doc/**/*.mdx`, run `make lint_docs` and fix the prose until it reports 0 errors and 0 warnings. Use the make target, as `vale` on its own misses text inside components like `<Step>`. When Vale rejects a correct name, add it to `.vale/styles/config/vocabularies/AgentSDK/accept.txt`. Changing a rule in `.vale.ini` is the user's call.
