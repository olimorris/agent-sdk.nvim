# AGENTS.md

## Use the glossary's terms

[`doc/GLOSSARY.md`](doc/GLOSSARY.md) fixes this project's terms. Read it before you name anything in code or write docs, a commit message, or a PR body, and use its word for each concept. When a change introduces a concept the glossary lacks, add the term in the same PR.

## Name things for a reader new to the code

A name says what the value holds, or what the function does, to someone who hasn't read the code around it. `_written_names` fails, as every name is written by someone. When a name needs a comment to explain it, look first for a simpler design that doesn't need the value, then for a more specific name. Functions start with a verb, and booleans read as a question, like `is_visible`.

## Golden rule: HTTP and ACP are interchangeable

A plugin's code must work unchanged whether the user picks an HTTP adapter or an ACP agent. Before adding or renaming any event, reply or session field, check what the other transport emits for the same thing and use that name, even where ACP's spec or the provider's API names it differently. Only a field with no counterpart on the other side keeps its spec name. The reasoning is in [ADR 0003](doc/adr/0003-one-session-api-for-http-and-acp.md), and the remaining differences are listed in `doc/transports.mdx`.

## No vendor adapters

The SDK ships one adapter per API format, never one per provider, and a provider that needs built-in support, like Copilot, gets an extension in `agentsdk.extensions`. If an extension can't reach what it needs, make the base adapter more extensible instead. See [ADR 0026](doc/adr/0026-one-adapter-per-api-format-plus-extensions.md).

## Contracts are frozen

A file in `tests/contracts/` is what a released version promised plugins. When one fails, fix the SDK and never the contract, even when your change is what the user asked for. To add to the API or change it, follow "Change the API" in [`CONTRIBUTING.md`](CONTRIBUTING.md). See [ADR 0035](doc/adr/0035-frozen-contracts-hold-the-sdk-to-each-released-version.md).

## Test logic directly

When a `local` function has several cases to test, put it on its module, as `Client.merge_body()` is in `lua/agentsdk/http/init.lua`, and test each case by calling it with an input and checking what it returns. Then keep one test that goes through a session or request, to prove the function is used where it should be. A function on an internal module isn't part of the plugin API, so leave it out of the docs and contracts.

Behaviour a plugin relies on is still tested through the public API, and a simple helper stays `local`.

## Fix only what you can show is broken

Before fixing a bug you found by reading, write the test that fails because of it. If you can't run Neovim, check its docs or source (`$VIMRUNTIME`), as a fake you wrote holds the same wrong assumption you do. If you still can't confirm the bug, report it and leave the code alone.

## Async work can be stopped at any point

- A top-level `vim.async` task starts at once. One started inside another waits until its parent next awaits
- A task resumes wherever its callback fired, often where the editor's API can't be called. Run `vim.async.await(vim.schedule)` before touching the editor
- After every await, check that the work is still wanted. The user may have closed the session or stopped the prompt
- `task:close()` takes effect at the next await, so cleanup after that await is skipped. Put work that has to finish in a detached task: `vim.async.await(vim.async.run(fn):detach())`
- A failed task that nothing awaits says nothing. Call `:raise_on_error()` on it, or turn the failure into the error the plugin expects
- For each process, timer and file you open, find what closes it on success, on error, and when the user stops early

## Check values from outside

When something from a user, plugin, agent or provider becomes a path, a name or a command, ask what an empty value, an absolute path or odd characters would do. Don't guard against what no caller can send.

## Code style

`make lint` checks these, and CI runs it:

- A function's docblock describes it in one sentence on one line, ideally under 80 characters and never over 120. Reasons and caveats go in `--` comments inside the function
- Params are alphabetical: `self` first, then required, then optional, then callbacks. `@field` lines and the keys of a table type are alphabetical too
- A function on a module or class takes one param, and only a `local` function can take several. When it needs more than one value, that param is an `opts` table. See [ADR 0029](doc/adr/0029-module-functions-take-one-opts-table.md)

It can't check these:

- Default to no comment. Where one is needed, say why, never what
- Return `nil, err` for a failure the caller can expect, and call `error()` for a programmer's mistake
- Return several related values as one table with named fields

## Decisions

Architecture decisions live in `doc/adr/`. Before planning or changing code, run `python3 doc/adr/adr.py find <paths you'll change>` and read the ADRs that bear on the change. Keep to them unless the user asks for something different.

When you make a decision that's expensive to reverse, or replace an earlier one, record it in the same PR with `python3 doc/adr/adr.py new` (see `new --help`), then run `python3 doc/adr/adr.py check`.

## Docs changes regenerate the vimdoc

`doc/agentsdk.txt` is what users read in `:help agentsdk`, and it's generated from the docs site's pages. After changing any page in `doc/**/*.mdx`, `doc/docs.json`, or `scripts/*vimdoc*`, run `make vimdoc` and commit the result in the same PR. When you rename a heading, check `SKIP` in `scripts/panvimdoc-mdx.lua` for its old anchor. If `doc/agentsdk.txt` conflicts, resolve the pages first, then run `make vimdoc` again.

## Docs follow the style guide

Before writing or editing `README.md` or any page in `doc/**/*.mdx`, read [`doc/STYLE.md`](doc/STYLE.md). It sets who each page addresses, how it opens, its headings, and its shape. Vale checks none of those.

After editing `README.md` or any page in `doc/**/*.mdx`, run `make lint_docs` and fix the prose until it reports 0 errors and 0 warnings. Use the make target, as `vale` on its own misses text inside components like `<Step>`. When Vale rejects a correct name, add it to `.vale/styles/config/vocabularies/AgentSDK/accept.txt`. When you add an "Avoid" term to the glossary that's never right in the docs, add it to `.vale/styles/AgentSDK/Terms.yml` too. Changing a rule in `.vale.ini` is the user's call.
