# The SDK ships a public test adapter

A plugin built on the SDK needs tests that run with no API keys and no network. `require("agentsdk.test").adapter({ replies = ... })` replays scripted events through the real session code, so a plugin's tests exercise the same handlers, history and requests as a real adapter. Tests add it through `agentsdk.setup()`, standing in for the user.

## Considered options

- **Leave plugins to stub the SDK:** rejected. Every plugin would write its own fake, and the fakes would drift from how the SDK behaves
