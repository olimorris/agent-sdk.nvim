# AGENTS.md

## Use the glossary's terms

[`doc/GLOSSARY.md`](doc/GLOSSARY.md) fixes this project's terms. Read it before you name anything in code or write docs, a commit message, or a PR body, and use its word for each concept. When a change introduces a concept the glossary lacks, add the term in the same PR.

## Golden rule: HTTP and ACP are interchangeable

A plugin's code must work unchanged whether the user picks an HTTP adapter or an ACP agent. Before adding or renaming any event, reply or session field, check what the other transport emits for the same thing and use that name, even where ACP's spec or the provider's API names it differently. Only a field with no counterpart on the other side keeps its spec name. The reasoning is in [ADR 0003](doc/adr/0003-one-session-api-for-http-and-acp.md), and the remaining differences are listed in `doc/INTEGRATING.md`.

## No vendor adapters

The SDK ships one adapter per API format, never one per provider, and a provider that needs built-in support, like Copilot, gets an extension in `agentsdk.extensions`. If an extension can't reach what it needs, make the base adapter more extensible instead. See [ADR 0026](doc/adr/0026-one-adapter-per-api-format-plus-extensions.md).

## Decisions

Architecture decisions live in `doc/adr/`. Before planning or changing code, run `python3 doc/adr/adr.py find <paths you'll change>` and read the ADRs that bear on the change. Keep to them unless the user asks for something different.

When you make a decision that's expensive to reverse, or replace an earlier one, record it in the same PR with `python3 doc/adr/adr.py new` (see `new --help`), then run `python3 doc/adr/adr.py check`.

## Docs pass Vale

After editing `README.md` or any page in `doc/**/*.mdx`, run `make lint_docs` and fix the prose until it reports 0 errors and 0 warnings. Use the make target, as `vale` on its own misses text inside components like `<Step>`. When Vale rejects a correct name, add it to `.vale/styles/config/vocabularies/AgentSDK/accept.txt`. Changing a rule in `.vale.ini` is the user's call.
