---
date: 2026-12-24
topics: ["adapters"]
paths: ["lua/agentsdk/http/**"]
amends: [27]
---

# The HTTP client sends a request and reads its response in separate modules

## Context

`lua/agentsdk/http/init.lua` was a port of CodeCompanion's `http.lua` ([0027](0027-transports-and-adapters-port-codecompanion.md)). Its `Client:request` sent the request and read the response, and passed both to the connection through callbacks.

- A request's temporary files can hold credentials, and were deleted in eight places. Two releases fixed files that were left behind
- An HTTP error was reported after `done`, so `done` had to wait a tick to see whether an error followed
- Reading a response could only be tested through a session and a fake curl

## Decision

- `sender.lua` sends one request. It creates the temporary files, runs curl and deletes the files however the request ends. A prompt's POST and `Client:get` both use it, and nothing else creates or deletes request files
- `response_reader.lua` turns one response into events. It gets the prepared adapter, each line as it arrives, then how the request ended. It sends nothing and never waits, so it uses no `vim.async`, `vim.schedule` or timers
- `init.lua` joins the two. It reads the ending once the request's task is over, so events are emitted outside that task

This changes 0027 for the HTTP client only. The adapters, their handler names and the ACP client still follow it.

## Alternatives rejected

- **Keep CodeCompanion's structure and fix each leak:** every new way for a request to end needs its own cleanup, and the last two leaks came from missing one
- **Read the response inside the request's task:** a task that a plugin's handler starts would belong to the SDK's, and stop with it

## Consequences

- A fix to CodeCompanion's `http.lua` has to be carried over by hand
- Reading is tested with an adapter and lines, with no session or fake curl
- The files are deleted before the ending is read, so an adapter handler that raises there can't leave them behind
