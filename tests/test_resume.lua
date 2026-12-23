local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_acp = dofile("tests/fake_acp.lua")

local eq = MiniTest.expect.equality

local agent

local function chunk(kind, text, message_id)
  return { sessionUpdate = kind, content = { type = "text", text = text }, messageId = message_id }
end

local function finish(message)
  agent.send({ id = message.id, result = { stopReason = "end_turn" } })
end

local function adapter(config)
  agentsdk.setup({ adapters = { agent = config or { base = "acp", commands = { default = { "some-agent" } } } } })
  return assert(sdk.adapter("agent"))
end

local function list(from)
  local task = vim.async.run(function()
    return sdk.past_sessions(from)
  end)
  return task:wait(1000)
end

-- Records what a plugin's handlers see, in order
local function recorder()
  local seen = {}
  local function on(name, field)
    return function(data)
      seen[#seen + 1] = { name, data[field] }
    end
  end
  return seen,
    {
      prompt = on("prompt", "prompt"),
      text = on("text", "text"),
      reasoning = on("reasoning", "text"),
      tool_update = on("tool_update", "status"),
      done = on("done", "text"),
      error = on("error", "message"),
      request = { tool_call = on("tool_call", "title") },
    }
end

local PAST = {
  chunk("user_message_chunk", "Read ", "m1"),
  chunk("user_message_chunk", "init.lua", "m1"),
  chunk("agent_thought_chunk", "hmm"),
  { sessionUpdate = "tool_call", toolCallId = "t1", title = "Read init.lua", kind = "read", status = "pending" },
  { sessionUpdate = "tool_call_update", toolCallId = "t1", status = "completed" },
  chunk("agent_message_chunk", "It sets the leader key"),
  chunk("user_message_chunk", "Thanks", "m2"),
  chunk("user_message_chunk", "Bye", "m3"),
  chunk("agent_message_chunk", "See you"),
}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agent = fake_acp.install()
    end,
    post_case = function()
      agent.restore()
    end,
  },
})

T["past sessions"] = MiniTest.new_set()

T["past sessions"]["every page is listed for the current directory, and the agent is then stopped"] = function()
  agent.pages = {
    first = {
      sessions = { { sessionId = "a", cwd = "/x", title = "Fix auth", updatedAt = "2026-12-01T10:00:00Z" } },
      nextCursor = "2",
    },
    ["2"] = { sessions = { { sessionId = "b", cwd = "/x", title = vim.NIL } }, nextCursor = vim.NIL },
  }
  local sessions, err = list(adapter())

  eq(err, nil)
  eq(sessions, { { id = "a", title = "Fix auth", updated_at = "2026-12-01T10:00:00Z" }, { id = "b" } })
  eq(agent.methods("session/list")[1].params.cwd, vim.fn.getcwd())
  eq(#agent.methods("session/new"), 0)
  eq(agent.job.killed, "sigterm")
end

T["past sessions"]["an agent that can't list them is asked nothing and says why"] = function()
  local sessions, err = list(adapter())
  eq({ sessions, err }, { nil, "AgentSDK: the agent can't list its past sessions" })
  eq(#agent.methods("session/list"), 0)
end

T["past sessions"]["closing the task stops the agent"] = function()
  agent.pages = {}
  agent.silent["session/list"] = true
  local task = vim.async.run(function()
    return sdk.past_sessions(adapter())
  end)
  vim.wait(1000, function()
    return #agent.methods("session/list") == 1
  end)
  task:close()
  vim.wait(1000, function()
    return agent.job.killed ~= nil
  end)
  eq(agent.job.killed, "sigterm")
end

T["an adapter that supports neither call says so rather than raising"] = function()
  local http = adapter({
    type = "acp",
    connect = function()
      return { close = function() end }
    end,
  })
  local sessions, list_err = list(http)
  eq({ sessions, list_err }, { nil, "AgentSDK: the adapter agent doesn't keep past sessions" })

  local seen, on = recorder()
  sdk.session({ adapter = http, on = on }):resume({ id = "a" }):wait(1000)
  eq(seen, { { "error", "AgentSDK: the adapter agent can't reopen past sessions" } })
end

T["resume"] = MiniTest.new_set()

T["resume"]["the old conversation reaches the handlers in order, with each prompt whole"] = function()
  agent.past = PAST
  local seen, on = recorder()
  local reply = sdk.session({ adapter = adapter(), on = on }):resume({ id = "s1" }):wait(1000)

  eq(seen, {
    { "prompt", "Read init.lua" },
    { "reasoning", "hmm" },
    { "tool_call", "Read init.lua" },
    { "tool_update", "completed" },
    { "text", "It sets the leader key" },
    { "prompt", "Thanks" },
    { "prompt", "Bye" },
    { "text", "See you" },
    { "done", "See you" },
  })
  eq(reply.tool_calls, {})
end

T["resume"]["the old conversation is in session.messages, and the next prompt carries on in the same session"] = function()
  agent.past = PAST
  agent.on_prompt = finish
  local session = sdk.session({ adapter = adapter() })
  session:resume({ id = "s1" }):wait(1000)

  local roles = vim.tbl_map(function(message)
    return { message.role, message.content }
  end, session.messages)
  eq(roles, {
    { "user", "Read init.lua" },
    { "llm", "It sets the leader key" },
    { "user", "Thanks" },
    { "user", "Bye" },
    { "llm", "See you" },
  })
  eq(#session.messages[2].tools.calls, 1)

  session:prompt({ content = "One more thing" }):wait(1000)
  eq(agent.methods("session/load")[1].params.sessionId, "s1")
  eq(agent.methods("session/prompt")[1].params.sessionId, "s1")
  eq({ #agent.spawns, #agent.methods("session/new") }, { 1, 0 })
end

T["resume"]["the plugin's tools work in a reopened session, and its old calls look as they do over HTTP"] = function()
  local fix = { name = "fix", description = "Fix a word" }
  local word = { word = "teh" }
  agent.mcp_capabilities = { acp = true }
  agent.past = {
    chunk("user_message_chunk", "Fix it"),
    { sessionUpdate = "tool_call", toolCallId = "t1", name = "mcp__agentsdk__fix", rawInput = word },
    {
      sessionUpdate = "tool_call",
      toolCallId = "t2",
      rawInput = { server = "agentsdk", tool = "fix", arguments = word },
      _meta = { is_mcp_tool_call = true },
    },
  }

  local calls = {}
  local session = sdk.session({
    adapter = adapter(),
    tools = { fix },
    on = {
      request = {
        tool_call = function(data)
          calls[#calls + 1] = { data.name, data.arguments, data.needs_result }
        end,
      },
    },
  })
  session:resume({ id = "s1" }):wait(1000)

  eq(calls, { { "fix", word, false }, { "fix", word, false } })
  eq(agent.methods("session/load")[1].params.mcpServers, {
    { type = "acp", name = "agentsdk", serverId = "agentsdk" },
  })
  eq(session.adapter.capabilities.tools, true)
end

T["resume"]["a last prompt the agent never answered is still delivered and kept"] = function()
  agent.past = { chunk("user_message_chunk", "Hello?") }
  local seen, on = recorder()
  local session = sdk.session({ adapter = adapter(), on = on })
  session:resume({ id = "s1" }):wait(1000)
  eq(seen, { { "prompt", "Hello?" }, { "done", "" } })
  eq(session.messages, { { role = "user", content = "Hello?" } })
end

T["resume"]["fires no User events, as nothing in it is new"] = function()
  agent.past = PAST
  local fired = {}
  local id = vim.api.nvim_create_autocmd("User", {
    pattern = "AgentSDK*",
    callback = function(args)
      fired[#fired + 1] = args.match
    end,
  })
  sdk.session({ adapter = adapter() }):resume({ id = "s1" }):wait(1000)
  vim.api.nvim_del_autocmd(id)
  eq(fired, {})
end

T["resume"]["an agent that can't reopen sessions is an error, and never starts a new one"] = function()
  local seen, on = recorder()
  sdk.session({ adapter = adapter(), on = on }):resume({ id = "s1" }):wait(1000)
  eq(seen, { { "error", "AgentSDK: the agent can't reopen past sessions" } })
  eq({ #agent.methods("session/load"), #agent.methods("session/new") }, { 0, 0 })
end

T["resume"]["after a failure the session keeps nothing, and can resume again"] = function()
  agent.past = PAST
  agent.load_error = "Session not found"
  local session = sdk.session({ adapter = adapter() })
  local _, err = session:resume({ id = "gone" }):wait(1000)
  eq(err.message, "AgentSDK: the agent couldn't reopen the session: Session not found")
  eq(session.messages, {})
  eq(agent.job.killed, "sigterm")

  agent.load_error = nil
  local reply = session:resume({ id = "s1" }):wait(1000)
  eq(reply.text, "See you")
end

T["resume"]["closing the task stops the agent and ends in a stopped error"] = function()
  agent.past = PAST
  agent.silent["session/load"] = true
  local stopped
  local session = sdk.session({
    adapter = adapter(),
    on = {
      error = function(data)
        stopped = data.cancelled
      end,
    },
  })
  local task = session:resume({ id = "s1" })
  vim.wait(1000, function()
    return #agent.methods("session/load") == 1
  end)
  task:close()
  vim.wait(1000, function()
    return stopped ~= nil
  end)
  eq({ stopped, agent.job.killed, session.messages }, { true, "sigterm", {} })
end

T["resume"]["raises once the session has started"] = function()
  agent.on_prompt = finish
  local session = sdk.session({ adapter = adapter() })
  session:prompt({ content = "hi" }):wait(1000)
  MiniTest.expect.error(function()
    session:resume({ id = "s1" })
  end, "already started")
end

T["the test adapter scripts past sessions and what reopening one replays"] = function()
  local scripted = require("agentsdk.test").adapter({
    type = "acp",
    past_sessions = { { id = "a", title = "Fix auth" } },
    replies = {
      { { type = "prompt", prompt = "Hi" }, { type = "text", text = "Hello" }, { type = "done" } },
    },
  })
  local resolved = adapter(scripted)
  eq(list(resolved), { { id = "a", title = "Fix auth" } })

  local seen, on = recorder()
  sdk.session({ adapter = resolved, on = on }):resume({ id = "a" }):wait(1000)
  eq(seen, { { "prompt", "Hi" }, { "text", "Hello" }, { "done", "Hello" } })
  eq(scripted.requests, { { resume = "a" } })
end

T["resume"]["commands, a title and context usage reach the plugin with the old conversation"] = function()
  agent.past = {
    PAST[1],
    { sessionUpdate = "session_info_update", title = "Leader key" },
    { sessionUpdate = "available_commands_update", availableCommands = { { name = "plan", description = "Plan" } } },
    { sessionUpdate = "usage_update", used = 10, size = 100 },
    PAST[2],
    PAST[6],
  }
  local seen, on = recorder()
  for _, name in ipairs({ "title", "available_commands", "context_usage" }) do
    on[name] = function(data)
      seen[#seen + 1] = { name, data }
    end
  end
  local session = sdk.session({ adapter = adapter() })
  session:resume({ id = "s1", on = on }):wait(1000)

  local commands = { { name = "plan", description = "Plan" } }
  eq(seen, {
    { "title", { title = "Leader key" } },
    { "available_commands", { available_commands = commands } },
    { "context_usage", { used = 10, context_window = 100 } },
    { "prompt", "Read init.lua" },
    { "text", "It sets the leader key" },
    { "done", "It sets the leader key" },
  })
  eq({ session.title, session.available_commands }, { "Leader key", commands })
  eq(session.context_usage, { used = 10, context_window = 100 })
end

T["resume"]["a failure forgets what the agent said about the past session"] = function()
  agent.past = {}
  agent.load_error = "Session not found"
  agent.silent["session/load"] = true
  local session = sdk.session({ adapter = adapter() })
  local task = session:resume({ id = "s1" })
  vim.wait(1000, function()
    return #agent.methods("session/load") == 1
  end)
  agent.update({ sessionUpdate = "session_info_update", title = "Leader key" })
  vim.wait(1000, function()
    return session.title ~= nil
  end)
  eq(session.title, "Leader key")
  agent.exit(1)
  task:wait(1000)
  eq(session.title, nil)
end

return T
