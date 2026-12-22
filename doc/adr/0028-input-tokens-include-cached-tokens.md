---
date: 2026-12-22
topics: ["acp", "sessions"]
paths: ["lua/agentsdk/acp/init.lua", "lua/agentsdk/http/init.lua", "lua/agentsdk/adapters/http/*.lua", "lua/agentsdk/extensions/copilot.lua"]
---

# Input tokens include cached tokens

## Context

Every provider and agent reports how many tokens went in, but they disagree on whether that includes tokens read from or written to the provider's cache. For one prompt of 1,000 tokens with 900 cached, OpenAI says 1,000 and Anthropic says 100. Claude Code and Codex say 100 over ACP, and Gemini CLI says 1,000. A plugin showing the count was wrong by up to ten times, depending on the adapter the user picked, which breaks [0003](0003-one-session-api-for-http-and-acp.md).

## Decision

`usage.input_tokens` counts every token sent to the model, cached or not. `cache_read_input_tokens` and `cache_creation_input_tokens` are parts of it, and `nil` when they weren't reported.

- An HTTP adapter whose provider leaves cached tokens out adds them back in `parse_tokens`
- The ACP client adds them back when the agent's own numbers show they were left out: its `totalTokens` equals input, output and cached tokens added together, or it reports more cached tokens than input. It never checks which agent it's talking to

## Alternatives rejected

- **Count only uncached tokens:** a plugin would have to add three numbers to say how big a prompt was. It also contradicts ACP's draft, which includes cached tokens
- **Pass on what each provider reports:** the plugin would need to know the provider to read the number
- **A list of agents that leave cached tokens out:** it goes stale when an agent changes, and misses agents we haven't seen

## Consequences

- A new HTTP adapter must check what its provider's input count includes
- An agent that leaves cached tokens out, sends no total, and has fewer cached than uncached tokens is still reported too low. No agent we've checked does this
- `output_tokens` isn't fully unified. Gemini CLI leaves reasoning out of it, and its numbers don't show that it did
