---
date: 2026-12-22
topics: ["sessions", "acp", "history"]
paths: ["lua/agentsdk/session.lua", "lua/agentsdk/store.lua", "lua/agentsdk/acp/**", "lua/agentsdk/http/**", "doc/INTEGRATING.md"]
amends: [3]
---

# HTTP and ACP get the same capabilities where it's sensible

## Context

ADR 0003 gives both transports one API, and turns a feature one side can't support into a no-op on that side. The plugin's code then runs on both, but the user's experience still depends on the adapter they picked. A plugin author who wants a feature everywhere has to build the missing half.

Past sessions showed the cost. An agent keeps its sessions, so `/resume` worked on ACP alone. On HTTP each plugin would have had to save the history, list it and draw it again itself.

## Decision

- When one transport has a capability the other lacks, the SDK supplies it on the other, behind the same calls, handlers and fields
- It does so when all of these hold:
  - The SDK already has what it needs, such as the HTTP history it owns (ADR 0005)
  - It works the same for every plugin, so it isn't a choice that belongs to the plugin (ADR 0001)
  - It doesn't weaken what the user is protected from, such as commands run without a permission request (ADR 0011)
- When one doesn't hold, ADR 0003's no-op stands, and `doc/INTEGRATING.md` lists the difference
- A capability that writes the user's data to disk is off until the plugin asks for it
- A new capability on one transport comes with an answer for the other: built, planned, or listed as a difference with the reason

Past sessions are the first case. `sdk.session({ save = true })` saves an HTTP session after each reply, for `sdk.past_sessions()` and `session:resume()` to use as they do on ACP. An agent ignores `save`, as it decides what it keeps.

## Alternatives rejected

- **Leave the gap to plugins:** each would build its own store, and a plugin tested on one transport would lack the feature on the other
- **Match everything:** some gaps shouldn't close. Giving an HTTP model an agent's built-in tools would make the SDK an agent loop, and giving an agent the plugin's `tools` isn't possible
- **Save every HTTP session:** agents do, but a user who sends one question from a plugin doesn't expect a copy on disk
- **One list per plugin:** an agent can't tell which plugin started a session, so the two transports would differ again

## Consequences

- A plugin author writes `/resume` once
- The SDK now stores conversations, unencrypted but readable only by the user's account. Plugins that save should tell their users
- The SDK never deletes a saved session, so the folder grows until the user clears it
- Saved sessions are found by the adapter's name and the directory, so renaming either hides them
- The history's message format is now on disk, so changing it means reading the old one too. Each file records a version for this
- A replayed HTTP tool call has `needs_result = false`. A plugin that ignores the field runs the tool again
