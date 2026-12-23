---
date: 2026-12-23
topics: ["acp", "adapters", "sessions"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/acp/**", "lua/agentsdk/adapters/acp/**", "doc/configure/providers.mdx", "doc/reference/permissions.mdx"]
amends: [16]
status: proposed
---

# A plugin can make an agent ask first, with values from the user's adapter

## Context

A plugin's permission handler only sees what the agent asks about. An agent that doesn't ask edits files and runs commands whatever the plugin's permission policy says.

A plugin can pass `mode` to `sdk.session()`, but the values are each agent's own ([0016](0016-parameters-are-shared-by-http-and-acp.md)). A value the agent doesn't offer ends the prompt in an error, so a plugin that works with any agent can't pass one.

### What makes each agent ask

Each agent was sent one file edit and `touch made.txt` through the SDK on 2026-12-23, in a throwaway directory. "Asked" means the request reached `on.request.permission`.

| Agent | Setting that makes it ask | File edit | Command | Without the setting | Source |
| --- | --- | --- | --- | --- | --- |
| Claude Code | `parameters.mode = "default"` | Asked | Asked | Neither asked | Live run, `claude-agent-acp` 0.119.1 |
| Codex | `parameters.mode = "read-only"` | Asked | Asked | Neither asked | Live run, `codex-acp` 2.16.1 |
| Gemini CLI | `--approval-mode default` in `commands.default` | Asks | Asks | The same, as `default` is its default | Docs only: [the flag](https://github.com/google-gemini/gemini-cli/blob/main/docs/cli/cli-reference.md) and [what it asks about](https://github.com/google-gemini/gemini-cli/blob/main/docs/reference/policy-engine.md) |
| OpenCode | `OPENCODE_PERMISSION = '{"edit":"ask","bash":"ask"}'` in `env` | Asked | Asked | Neither asked | Live run, `opencode` 1.19.6 |

- **Gemini CLI** 0.74.1 couldn't run. The sign-in method saved on the test machine is an API key, and no key was set. Choosing another method would have overwritten the saved one. The flag still matters, as `general.defaultApprovalMode` in the user's `settings.json` can change the default
- **OpenCode** ran signed out, on its free `big-pickle` model, with an empty config folder. The saved login's API key had expired

The setting isn't enough on its own. More live runs, with it on, showed:

| Agent | Case | Result |
| --- | --- | --- |
| Claude Code | `ls -la` | Didn't ask |
| Codex | `ls -la` | Didn't ask |
| OpenCode | `ls -la` | Asked |
| Claude Code | `.claude/settings.local.json` allows edits and `touch` | Neither asked |
| Claude Code | The same rules in `.claude/settings.json`, in a folder the user hasn't trusted | Both asked |
| OpenCode | The project's `opencode.json` allows `touch` | Both asked |
| OpenCode | The project's `opencode.json` allows both for its `build` agent | Neither asked |

The four settings are three different kinds: an option, a command-line flag and an environment variable. The last two only work when the agent starts. No single ACP call could replace them.

## Decision

Build one setting, `ask_first`. The plugin turns it on, and the user's adapter holds the values that make its agent ask. The SDK knows no agent's names.

The user copies this from the agent's section of `doc/configure/providers.mdx`:

```lua
codex = {
  base = "acp",
  commands = { default = { "codex-acp" } },
  ask_first = { parameters = { mode = "read-only" } },
},
```

The plugin asks for it, whichever adapter the user picked:

```lua
sdk.session({ adapter = adapter, ask_first = true, on = { ... } })
```

- **Who turns it on:** the plugin, per session. It's off by default, so nothing changes for a plugin that doesn't use it. A user who always wants to be asked puts the same values in the adapter's own `parameters`, `env` or `commands`, which works today
- **Where the names live:** in the user's adapter, or in a third-party adapter. `ask_first` takes `commands`, `env` and `parameters`, and is inherited from the `base` like any other field
- **What it does:** before the agent starts, the SDK merges `ask_first` over the adapter. Its values win over the user's `parameters` and over a `mode` the plugin passes. A list, such as a command, is replaced whole
- **On HTTP:** nothing, and no error. A model can only act through the plugin's tools, which the plugin runs, and MCP servers, whose tools go to the permission handler unless the user has allowed them
- **An agent the SDK doesn't know:** the SDK knows none of them, so all are treated alike. If the adapter has no `ask_first`, the prompt ends in an error before the agent starts. The error names the adapter and says what to add
- **An agent that can't be made to ask:** its adapter has no `ask_first`, so it gets the same error. To warn the user and carry on without it instead, a plugin checks `adapter.type == "acp" and not adapter.ask_first` beforehand. The type matters, as an HTTP adapter has no `ask_first` and needs none
- **A value the agent refuses:** the prompt ends in the error it does today, before the agent is sent the prompt

An error is the right answer on ACP because the plugin asked for a protection it wouldn't get. Ignoring that would leave the user believing they'd be asked.

This changes one part of 0016: a session takes a fourth setting beside `mode`, `model` and `thought_level`. It keeps 0016's reason, as `true` means the same on both transports.

The glossary needs one new term when this is built. **Ask first**: to have an agent send a permission request before it edits a file or runs a command.

### What it can never promise

`ask_first` makes an agent ask more. It isn't a sandbox, and the docs mustn't call it one.

- **The user's own rules can still win.** If their agent settings already allow a command, it runs and the plugin never hears of it. This happened with Claude Code and OpenCode above. Codex documents the same for its [rules](https://learn.chatgpt.com/docs/agent-configuration/rules), and Gemini CLI for its user policies. The SDK can't see these rules, so it can't warn about them
- **Commands the agent considers safe don't ask.** Claude Code has [a list of read-only commands](https://code.claude.com/docs/en/permissions#read-only-commands), and Codex runs what its read-only sandbox permits
- **An "always" answer lasts.** After the plugin picks an `allow_always` option, the agent stops asking about that kind of call, and some agents save the answer for later sessions
- **Only edits and commands are covered.** Reads, web requests, MCP servers' tools, hooks and subagents follow the agent's own rules, and weren't tested
- **It isn't locked.** `session:set_option()`, or the agent itself, can change the mode later
- **It's only as right as the user's config.** The SDK can't check that a value makes an agent ask. A wrong one the agent accepts fails silently
- **It can go out of date.** An agent's next release can change what a value means

## Alternatives rejected

| Option | [0003](0003-one-session-api-for-http-and-acp.md): same code on any adapter | [0026](0026-one-adapter-per-api-format-plus-extensions.md): no vendor adapters |
| --- | --- | --- |
| **`ask_first`, with values in the adapter (recommended)** | Fits. One boolean, and a no-op on HTTP | Fits. The values are the user's config |
| Leave it to the docs | Fits, but a plugin can't tell whether the agent will ask | Fits |
| The plugin passes each agent's `mode` | Breaks it. The plugin needs code per agent | Fits the letter, but moves the agent-specific code into every plugin |
| A table of agents in the SDK | Fits | Breaks it in spirit. It's a list of agents to keep up to date |
| An extension per agent in `agentsdk.extensions` | Fits | Stretches it. Extensions are for what needs code, and these are only config |
| Guess from the agent's options | Fits only where the guess is right | Fits, if no agent is named |

- **Leave it to the docs:** the runner-up, and the one to pick if no plugin needs to refuse an agent that won't ask. It costs nothing to build, and the user is as well protected once they've copied the setting. But a plugin that only means to read, such as a reviewer, can't ask for that protection or find out that it's missing. The user would also have to accept being asked in every plugin
- **The plugin passes each agent's `mode`:** this is possible today. It can't work for Gemini CLI, which offers no options ([0037](0037-a-sessions-options-can-be-read-and-changed-between-prompts.md)), or for OpenCode, whose modes are only `build` and `plan`
- **A table of agents in the SDK:** it would work with no config. But [0017](0017-one-acp-adapter.md) rejected presets because the SDK would have to keep up with each agent's releases, and that reason applies in full. OpenCode's [newer docs](https://opencode.ai/docs/permissions/) already describe a different permission format from the one tested here. A stale row would fail silently, in a feature people rely on for safety. The SDK would also have to recognise the agent from a command the user can rename or wrap. [0024](0024-an-agents-own-meta-can-fill-a-shared-field.md) doesn't cover it, as that exception leaves configuring an agent to config
- **An extension per agent:** these are 0017's presets under another name, with the same upkeep. The user would still have to switch their adapter to one
- **Guess from the agent's options:** no rule finds `default` on Claude Code and `read-only` on Codex without naming them, and the other two have no such option. Supporting ACP's older `session/set_mode` would let the SDK set Gemini CLI's mode, but not know which one to set

## Consequences

- A plugin author writes one line, and it means the same for every adapter
- A user who set up an agent before this gets an error from a plugin that uses `ask_first`, until they add the field. The message has to be good enough to fix it from
- The upkeep doesn't vanish. It stays in `doc/configure/providers.mdx`, which already has to track each agent. A wrong value there is a docs fix, not a release, but users who copied it keep the old one
- `OPENCODE_PERMISSION` holds all its rules in one value, so `ask_first` replaces any the user already set in `env`
- A user who starts their agent with another of the adapter's `commands` has to put that one in `ask_first` too, when the agent needs a flag
- `doc/reference/permissions.mdx` has to list what `ask_first` can't promise beside how to use it
- It adds to the API, so it's tested in the next minor version's contract
