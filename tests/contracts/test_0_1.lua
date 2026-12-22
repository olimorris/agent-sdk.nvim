--=============================================================================
-- What AgentSDK 0.1 promised. See doc/reference/versions.mdx
--
-- FROZEN once 0.1 is released. If a test here fails, fix the SDK, not the test.
-- Tests can be added, but never changed or removed while 0.1 is supported.
-- They use only what the docs promise, and the fakes in tests/, which can change
-- underneath as the SDK's internals do
--=============================================================================
local agentsdk = require("agentsdk")
local fake_acp = dofile("tests/fake_acp.lua")
local fake_http = dofile("tests/fake_http.lua")
local sdk = agentsdk.use({ plugin = "contract", version = "0.1" })
local test = require("agentsdk.test")

local eq = MiniTest.expect.equality

local DONE = { type = "done" }
local OPTIONS = {
  { id = "yes", name = "Allow", kind = "allow_once" },
  { id = "no", name = "Reject", kind = "reject_once" },
}
local TOOLS = {
  {
    name = "read_file",
    description = "Read a file",
    parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
  },
}

---Check that a value has at least these fields, as a later version can add more
local function has(actual, expected, path)
  path = path or "data"
  if type(expected) ~= "table" then
    return eq({ path, actual }, { path, expected })
  end
  eq({ path, type(actual) }, { path, "table" })
  for key, value in pairs(expected) do
    has(actual[key], value, path .. "." .. key)
  end
  if vim.islist(expected) then
    eq({ path, #actual }, { path, #expected })
  end
end

local function raises(message, fn)
  MiniTest.expect.error(fn, vim.pesc(message))
end

---Record each handler's call as { name, data }, with `answers` for requests
local function recorder(answers)
  local log = {}
  local function record(name)
    return function(data)
      log[#log + 1] = { name, data }
      if answers and answers[name] then
        answers[name](data)
      end
    end
  end
  local on = { request = {} }
  for _, name in ipairs({ "prompt", "text", "reasoning", "usage", "tool_update", "done", "error" }) do
    on[name] = record(name)
  end
  for name in pairs(answers or {}) do
    if on[name] == nil then
      on.request[name] = record(name)
    end
  end
  return log, on
end

local function names(log)
  return vim.tbl_map(function(entry)
    return entry[1]
  end, log)
end

---Start a session as a plugin does, on the test adapter
local function start(opts, session_opts)
  local scripted = test.adapter(opts)
  agentsdk.setup({ adapters = { scripted = scripted } })
  local adapter = assert(sdk.adapter("scripted"))
  return sdk.session(vim.tbl_extend("force", { adapter = adapter }, session_opts or {})), scripted
end

local function run(fn)
  return vim.async.run(fn):wait(1000)
end

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      agentsdk.setup({})
    end,
  },
})

--=============================================================================
-- What a plugin calls, on both transports
--=============================================================================
local both = MiniTest.new_set({ parametrize = { { "http" }, { "acp" } } })
T["on both transports"] = both

both["sdk.adapter() returns the user's adapter, or nil and an error"] = function(kind)
  local capabilities = { models = { "a", "b" }, reasoning = true, tools = true, vision = true }
  start({ type = kind, capabilities = capabilities })
  local adapter = sdk.adapter("scripted")
  has(adapter, { name = "scripted", type = kind, capabilities = capabilities })
  eq({ adapter:has_model("a"), adapter:has_model("c") }, { true, false })

  adapter.name = "changed"
  eq(sdk.adapter("scripted").name, "scripted")

  local missing, err = sdk.adapter("missing")
  eq({ missing, type(err) }, { nil, "string" })
end

both["a reply reaches each handler in order, and done gets all of it"] = function(kind)
  local log, on = recorder()
  local usage = { input_tokens = 10, output_tokens = 4, cache_read_input_tokens = 6, cache_creation_input_tokens = 2 }
  local session = start({
    type = kind,
    replies = {
      {
        { type = "reasoning", text = "hmm" },
        { type = "text", text = "Hel" },
        { type = "text", text = "lo" },
        vim.tbl_extend("error", { type = "usage" }, usage),
        DONE,
      },
    },
  }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  has(log, {
    { "reasoning", { text = "hmm" } },
    { "text", { text = "Hel" } },
    { "text", { text = "lo" } },
    { "usage", usage },
    { "done", { text = "Hello", reasoning = "hmm", tool_calls = {}, usage = usage } },
  })
  has(reply, { text = "Hello", reasoning = "hmm" })
  has(session.messages, {
    { role = "user", content = "hi" },
    { role = "llm", content = "Hello", reasoning = { content = "hmm" } },
  })
end

both["the adapter gets what the plugin passed to the session and the prompt"] = function(kind)
  local session, scripted = start({ type = kind, capabilities = { tools = true }, replies = { { DONE } } }, {
    mode = "plan",
    model = "m1",
    system_prompt = "Be brief",
    thought_level = "high",
    tools = TOOLS,
  })
  session:prompt({ content = { { type = "text", text = "hi" } }, stream = false }):wait(1000)
  has(scripted.requests[1], {
    content = { { type = "text", text = "hi" } },
    mode = "plan",
    model = "m1",
    stream = false,
    system_prompt = "Be brief",
    thought_level = "high",
    tools = TOOLS,
  })
end

both["stream = false runs the same handlers"] = function(kind)
  local log, on = recorder()
  local session = start({ type = kind, replies = { { { type = "text", text = "Hello" }, DONE } } }, { on = on })
  session:prompt({ content = "hi", stream = false }):wait(1000)
  has(log, { { "text", { text = "Hello" } }, { "done", { text = "Hello" } } })
end

both["a prompt's handlers replace the session's for that prompt only"] = function(kind)
  local log, on = recorder()
  local session = start({ type = kind, replies = { { DONE }, { DONE } } }, { on = on })
  local own = 0
  session
    :prompt({
      content = "one",
      on = {
        done = function()
          own = own + 1
        end,
      },
    })
    :wait(1000)
  session:prompt({ content = "two" }):wait(1000)
  eq({ own, names(log) }, { 1, { "done" } })
end

both["session:ask() returns the reply, or nil and the error"] = function(kind)
  local session = start({
    type = kind,
    replies = { { { type = "text", text = "Yes" }, DONE }, { { type = "error", message = "overloaded" } } },
  })
  has(
    run(function()
      return (session:ask({ content = "one" }))
    end),
    { text = "Yes" }
  )
  local reply, err = run(function()
    return session:ask({ content = "two" })
  end)
  eq(reply, nil)
  has(err, { message = "overloaded", prompt = "two", retry = "two" })
end

both["closing the task stops the reply, which ends in a cancelled error"] = function(kind)
  local log, on = recorder({ permission = function() end })
  -- Nothing answers the request, so the reply is still in progress when it's stopped
  local session = start({
    type = kind,
    replies = { { { type = "permission_request", tool_call = { kind = "read" }, options = OPTIONS }, DONE } },
  }, { on = on })
  local task = session:prompt({ content = "hi" })
  vim.wait(1000, function()
    return #log == 1
  end)
  raises("in progress", function()
    session:prompt({ content = "too soon" })
  end)
  task:close()
  vim.wait(1000, function()
    return #log == 2
  end)
  eq(names(log), { "permission", "error" })
  has(log[2][2], { cancelled = true, prompt = "hi", retry = "hi" })
end

both["a session has these fields, and can't be prompted once it's closed"] = function(kind)
  local session = start({ type = kind, model = "m1", capabilities = { tools = true } }, { tools = TOOLS })
  eq(type(session.id), "number")
  has(session, { closed = false, messages = {}, model = "m1", tools = TOOLS })
  eq(session.adapter.name, "scripted")
  session:close()
  eq(session.closed, true)
  raises("closed", function()
    session:prompt({ content = "hi" })
  end)
end

both["a permission request is answered with an option's id, or nil to cancel"] = function(kind)
  local function ask(tool_kind)
    return {
      type = "permission_request",
      tool_call = { id = "t1", title = "A tool", kind = tool_kind },
      options = OPTIONS,
    }
  end
  local log, on = recorder({
    permission = function(data)
      data.respond(nil)
    end,
  })
  local replies = { { ask("read"), DONE }, { ask("read"), ask("execute"), DONE }, { ask("read"), DONE } }
  local session, scripted = start({ type = kind, replies = replies }, { on = on })
  session:prompt({ content = "cancel" }):wait(1000)
  has(log[1][2], { tool_call = { id = "t1", title = "A tool", kind = "read" }, options = OPTIONS })

  local policy = { request = { permission = sdk.permissions.allow({ "read" }) } }
  session:prompt({ content = "policy", on = policy }):wait(1000)

  -- With no handler, the SDK rejects
  local bare = sdk.session({ adapter = sdk.adapter("scripted") })
  bare:prompt({ content = "none" }):wait(1000)
  eq(scripted.responses, { vim.NIL, "yes", "no", "no" })
end

both["a past session is listed, then replayed through the handlers"] = function(kind)
  local log, on = recorder({ tool_call = function() end })
  local past = { { id = "a", title = "Fix auth", updated_at = "2026-12-01T10:00:00Z" } }
  local session, scripted = start({
    type = kind,
    past_sessions = past,
    replies = {
      {
        { type = "prompt", prompt = "Read it" },
        { type = "tool_call", id = "t1", name = "read_file", arguments = { path = "a.lua" } },
        { type = "text", text = "Done" },
        DONE,
      },
    },
  }, { on = on })
  has(
    run(function()
      return (sdk.past_sessions(sdk.adapter("scripted")))
    end),
    past
  )
  session:resume({ id = "a" }):wait(1000)
  has(log, {
    { "prompt", { prompt = "Read it" } },
    { "tool_call", { id = "t1", name = "read_file", needs_result = false } },
    { "text", { text = "Done" } },
    { "done", { text = "Done" } },
  })
  has(scripted.requests, { { resume = "a" } })
end

both["User events fire with these fields"] = function(kind)
  local fired = {}
  local id = vim.api.nvim_create_autocmd("User", {
    pattern = "AgentSDK*",
    callback = function(args)
      fired[#fired + 1] = { args.match, args.data }
    end,
  })
  local _, on = recorder({
    tool_call = function(data)
      data.respond("text")
    end,
  })
  local call = { type = "tool_call", id = "t1", name = "read_file", arguments = { path = "a.lua" } }
  local failed = { { type = "error", message = "overloaded" } }
  -- Over HTTP, a tool call's answer goes out in a second request
  local replies = kind == "http" and { { call, DONE }, { DONE }, failed } or { { call, DONE }, failed }
  local session = start({ type = kind, model = "m1", replies = replies }, { on = on })
  session:prompt({ content = "one" }):wait(1000)
  session:prompt({ content = "two" }):wait(1000)
  vim.api.nvim_del_autocmd(id)

  local shared = { session = session.id, adapter = { name = "scripted", type = kind, model = "m1" } }
  local function event(fields)
    return vim.tbl_extend("error", fields, shared)
  end
  has(fired, {
    { "AgentSDKPrompt", event({ prompt = "one" }) },
    {
      "AgentSDKToolCall",
      event({ id = "t1", name = "read_file", arguments = { path = "a.lua" }, needs_result = kind == "http" }),
    },
    { "AgentSDKDone", event({ reply = { text = "" } }) },
    { "AgentSDKPrompt", event({ prompt = "two" }) },
    { "AgentSDKError", event({ message = "overloaded", prompt = "two", retry = "two" }) },
  })
end

--=============================================================================
-- Where the transports differ
--=============================================================================
T["over HTTP, the plugin runs its tools and the prompt carries on"] = function()
  local log, on = recorder({
    tool_call = function(data)
      if data.id == "t1" then
        data.respond("local M = {}")
      else
        data.fail("no such file")
      end
    end,
  })
  local function call(id)
    return { type = "tool_call", id = id, name = "read_file", arguments = { path = "a.lua" } }
  end
  local session, scripted = start({
    capabilities = { tools = true },
    replies = { { call("t1"), call("t2"), DONE }, { { type = "text", text = "Empty" }, DONE } },
  }, { on = on, tools = TOOLS })
  session:prompt({ content = "hi" }):wait(1000)

  has(log[1][2], { id = "t1", name = "read_file", arguments = { path = "a.lua" }, needs_result = true })
  local updates = {}
  for _, entry in ipairs(log) do
    if entry[1] == "tool_update" then
      updates[entry[2].id] = entry[2]
    end
  end
  has(updates, {
    t1 = { status = "completed", output = "local M = {}" },
    t2 = { status = "failed", output = "no such file" },
  })
  has(scripted.requests[2].content, {
    { tool_call_id = "t1", content = "local M = {}" },
    { tool_call_id = "t2", content = "no such file", is_error = true },
  })
  eq(log[#log][1], "done")
  has(log[#log][2], {
    text = "Empty",
    tool_calls = { { id = "t1", status = "completed", output = "local M = {}" }, { id = "t2", status = "failed" } },
  })
  has(session.messages, {
    { role = "user", content = "hi" },
    {
      role = "llm",
      tools = { calls = { { id = "t1", type = "function", ["function"] = { name = "read_file" } }, { id = "t2" } } },
    },
    { role = "tool", content = "local M = {}", tools = { call_id = "t1" } },
    { role = "tool", content = "no such file", tools = { call_id = "t2" } },
    { role = "llm", content = "Empty" },
  })
end

T["over HTTP, a user's MCP server runs its tools, asking first unless they're allowed"] = function()
  local function call(tool)
    return { type = "tool_call", id = tool, name = "mcp__db__" .. tool, arguments = { text = "rows" } }
  end
  local scripted = test.adapter({
    capabilities = { tools = true },
    replies = { { call("echo"), call("fail"), DONE }, { DONE } },
  })
  agentsdk.setup({
    adapters = { scripted = scripted },
    mcp_servers = {
      db = {
        allowed_tools = { "echo" },
        command = { vim.v.progpath, "--clean", "-l", "tests/fake_mcp.lua" },
        env = { MCP_LIST = "echo,fail", MCP_LOG = vim.fn.tempname() },
      },
    },
  })
  local log, on = recorder({
    tool_call = function() end,
    permission = function(data)
      data.respond(data.options[1].id)
    end,
  })
  local session = sdk.session({ adapter = sdk.adapter("scripted"), mcp_servers = { "db" }, on = on })
  session:prompt({ content = "hi" }):wait(5000)

  local seen = { asked = {}, calls = {}, updates = {} }
  for _, entry in ipairs(log) do
    local name, data = entry[1], entry[2]
    if name == "permission" then
      table.insert(seen.asked, data.tool_call.id)
    elseif name == "tool_call" then
      seen.calls[data.id] = data
    elseif name == "tool_update" then
      seen.updates[data.id] = data
    end
  end
  eq(seen.asked, { "fail" })
  has(seen.calls, {
    echo = { name = "mcp__db__echo", title = "db: echo", kind = "other", needs_result = false },
    fail = { name = "mcp__db__fail", title = "db: fail", kind = "other", needs_result = false },
  })
  has(seen.updates, { echo = { status = "completed" }, fail = { status = "failed" } })
end

T["over HTTP, a plugin can replace the history"] = function()
  local session, scripted = start({ replies = { { DONE } } })
  eq(session:set_messages({ { role = "user", content = "Hi" }, { role = "llm", content = "Hello" } }), true)
  session:prompt({ content = "Again" }):wait(1000)
  has(scripted.requests[1].messages, { { content = "Hi" }, { content = "Hello" }, { role = "user" } })
end

T["on ACP, an agent owns its history"] = function()
  local ok, err = start({ type = "acp" }):set_messages({})
  eq({ ok, type(err) }, { false, "string" })
end

T["on ACP, a subagent's tool call names the call that started it"] = function()
  local log, on = recorder({ tool_call = function() end })
  local session = start({
    type = "acp",
    replies = {
      {
        { type = "tool_call", id = "t2", title = "Search", kind = "search", arguments = {}, parent_id = "t1" },
        { type = "tool_update", id = "t2", status = "completed", output = "found", parent_id = "t1" },
        DONE,
      },
    },
  }, { on = on })
  session:prompt({ content = "hi" }):wait(1000)
  has(log, {
    { "tool_call", { id = "t2", title = "Search", kind = "search", needs_result = false, parent_id = "t1" } },
    { "tool_update", { id = "t2", status = "completed", output = "found", parent_id = "t1" } },
    { "done", { tool_calls = { { id = "t2", status = "completed", output = "found", parent_id = "t1" } } } },
  })
end

T["on ACP, the agent asks the plugin to read and write files"] = function()
  local answers = {}
  local function record(name)
    return function(value)
      answers[#answers + 1] = { name, value }
    end
  end
  local log, on = recorder({
    read_file = function(data)
      data.respond("text")
    end,
    write_file = function(data)
      if data.content == "" then
        return data.fail("read-only")
      end
      data.respond()
    end,
  })
  local function write(content)
    return { type = "write_file", path = "/a", content = content, respond = record("wrote"), fail = record("failed") }
  end
  local read =
    { type = "read_file", path = "/a", line = 2, limit = 5, respond = record("read"), fail = record("failed") }
  local session = start({ type = "acp", replies = { { read, write("x"), write(""), DONE } } }, { on = on })
  session:prompt({ content = "hi" }):wait(1000)
  has(log[1], { "read_file", { path = "/a", line = 2, limit = 5 } })
  has(log[2], { "write_file", { path = "/a", content = "x" } })
  eq(answers, { { "read", "text" }, { "wrote" }, { "failed", "read-only" } })
end

--=============================================================================
-- The same fields from a real provider's and agent's messages
--=============================================================================
local function sse(...)
  local lines = {}
  for _, event in ipairs({ ... }) do
    lines[#lines + 1] = "data: " .. vim.json.encode(event)
  end
  return table.concat(lines, "\n\n") .. "\n\n"
end

T["Anthropic's stream gives the documented fields"] = function()
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  local usage = { input_tokens = 10, output_tokens = 1, cache_read_input_tokens = 6, cache_creation_input_tokens = 0 }
  local first = sse(
    { type = "message_start", message = { usage = usage } },
    { type = "content_block_start", index = 0, content_block = { type = "thinking", thinking = "" } },
    { type = "content_block_delta", index = 0, delta = { type = "thinking_delta", thinking = "hmm" } },
    { type = "content_block_stop", index = 0 },
    { type = "content_block_start", index = 1, content_block = { type = "tool_use", id = "t1", name = "read_file" } },
    { type = "content_block_delta", index = 1, delta = { type = "input_json_delta", partial_json = '{"path":"a"}' } },
    { type = "content_block_stop", index = 1 },
    { type = "message_delta", delta = { stop_reason = "tool_use" }, usage = { output_tokens = 4 } },
    { type = "message_stop" }
  )
  local second = sse(
    { type = "message_start", message = { usage = usage } },
    { type = "content_block_start", index = 0, content_block = { type = "text", text = "" } },
    { type = "content_block_delta", index = 0, delta = { type = "text_delta", text = "Hello" } },
    { type = "content_block_stop", index = 0 },
    { type = "message_delta", delta = { stop_reason = "end_turn" }, usage = { output_tokens = 4 } },
    { type = "message_stop" }
  )
  fake.on_call = function(call, number)
    fake_http.deliver(call, number == 1 and first or second)
  end

  local log, on = recorder({
    tool_call = function(data)
      data.respond("text")
    end,
  })
  agentsdk.setup({ adapters = { claude = { base = "anthropic", env = { api_key = "cmd:printf key" } } } })
  sdk.session({ adapter = sdk.adapter("claude"), on = on, tools = TOOLS }):prompt({ content = "hi" }):wait(1000)

  local counts = { input_tokens = 16, output_tokens = 4, cache_read_input_tokens = 6, cache_creation_input_tokens = 0 }
  has(log, {
    { "reasoning", { text = "hmm" } },
    { "usage", counts },
    { "tool_call", { id = "t1", name = "read_file", arguments = { path = "a" }, needs_result = true } },
    { "tool_update", { id = "t1", status = "completed", output = "text" } },
    { "text", { text = "Hello" } },
    { "usage", counts },
    { "done", { text = "Hello", reasoning = "hmm" } },
  })
end

T["an agent's messages give the documented fields"] = function()
  local agent = fake_acp.install()
  MiniTest.finally(agent.restore)
  agent.on_prompt = function(message)
    local function chunk(kind, text)
      agent.update({ sessionUpdate = kind, content = { type = "text", text = text } })
    end
    chunk("agent_thought_chunk", "hmm")
    agent.update({
      sessionUpdate = "tool_call",
      toolCallId = "t1",
      title = "Read a.lua",
      name = "Read",
      kind = "read",
      status = "pending",
      rawInput = { path = "a.lua" },
      _meta = { own = "extra" },
    })
    agent.send({
      id = 900,
      method = "session/request_permission",
      params = {
        sessionId = "s1",
        toolCall = { toolCallId = "t1", title = "Read a.lua", kind = "read" },
        options = { { optionId = "yes", name = "Allow", kind = "allow_once" } },
      },
    })
    agent.update({ sessionUpdate = "tool_call_update", toolCallId = "t1", status = "completed" })
    chunk("agent_message_chunk", "Hello")
    agent.send({
      id = message.id,
      result = { stopReason = "end_turn", usage = { inputTokens = 10, outputTokens = 4 } },
    })
  end

  local log, on = recorder({
    tool_call = function(data)
      data.respond("ignored")
    end,
    permission = function(data)
      data.respond(data.options[1].id)
    end,
  })
  agentsdk.setup({ adapters = { agent = { base = "acp", commands = { default = { "some-agent" } } } } })
  sdk.session({ adapter = sdk.adapter("agent"), on = on }):prompt({ content = "hi" }):wait(1000)

  has(log, {
    { "reasoning", { text = "hmm" } },
    {
      "tool_call",
      {
        id = "t1",
        title = "Read a.lua",
        name = "Read",
        kind = "read",
        status = "pending",
        arguments = { path = "a.lua" },
        meta = { own = "extra" },
        needs_result = false,
      },
    },
    {
      "permission",
      {
        tool_call = { id = "t1", title = "Read a.lua", kind = "read" },
        options = { { id = "yes", name = "Allow", kind = "allow_once" } },
      },
    },
    { "tool_update", { id = "t1", status = "completed" } },
    { "text", { text = "Hello" } },
    { "usage", { input_tokens = 10, output_tokens = 4 } },
    { "done", { text = "Hello", reasoning = "hmm" } },
  })
end

--=============================================================================
-- What every plugin shares, so no declared version protects it
--=============================================================================
T["the user's config still loads"] = function()
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  local ok, err = agentsdk.setup({
    adapters = {
      anthropic = "anthropic",
      gemini = "gemini",
      openai = "openai",
      openai_responses = "openai_responses",
      copilot = require("agentsdk.extensions.copilot"),
      deepseek = {
        base = "openai",
        url = "https://api.example.com/chat/completions",
        env = { api_key = "cmd:printf secret" },
        opts = { reasoning = true, tools = false, vision = false },
        parameters = { model = "flash", max_tokens = 100 },
        models = {
          flash = { formatted_name = "Flash", meta = { context_window = 1000, max_tokens = 100 } },
          pro = { opts = { can_reason = true, has_vision = true } },
        },
      },
      agent = {
        base = "acp",
        commands = { default = { "some-agent" } },
        defaults = { auth_method = "api-key", mcpServers = {}, timeout = 1000 },
        env = { TOKEN = "cmd:printf secret" },
        parameters = { mode = "plan", model = "opus" },
      },
    },
    http = { allow_insecure = true, proxy = "http://proxy:8080" },
    log_level = "off",
    mcp_servers = {
      database = { command = { "db-server" }, allowed_tools = { "read" }, env = { URL = "cmd:printf url" } },
    },
  })
  eq({ ok, err }, { true, nil })
  for _, name in ipairs({ "anthropic", "gemini", "openai", "openai_responses", "copilot" }) do
    has(sdk.adapter(name), { name = name, type = "http" })
  end
  has(sdk.adapter("agent"), { name = "agent", type = "acp" })

  local deepseek = sdk.adapter("deepseek")
  has(deepseek.capabilities, { models = { "flash", "pro" }, reasoning = true, tools = false, vision = false })
  sdk.session({ adapter = deepseek }):prompt({ content = "hi" })
  vim.wait(1000, function()
    return #fake.calls == 1
  end)
  has(fake.calls[1], {
    body = { model = "flash", max_tokens = 100 },
    insecure = true,
    proxy = "http://proxy:8080",
    url = "https://api.example.com/chat/completions",
  })
  eq(fake.calls[1].headers_text:find("Bearer secret", 1, true) ~= nil, true)
end

T["setup() returns false and an error for a bad log level"] = function()
  local ok, err = agentsdk.setup({ log_level = "loud" })
  eq({ ok, type(err) }, { false, "string" })
end

T["an adapter's handler can still call the one it replaces"] = function()
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  local openai = require("agentsdk.adapters.http.openai")
  agentsdk.setup({
    adapters = {
      mine = {
        base = "openai",
        env = { api_key = "cmd:printf key" },
        parameters = { model = "m1" },
        handlers = {
          request = {
            build_parameters = function(self, args)
              local params = openai.handlers.request.build_parameters(self, args)
              params.seed = 7
              return params
            end,
          },
        },
      },
    },
  })
  sdk.session({ adapter = sdk.adapter("mine") }):prompt({ content = "hi" })
  vim.wait(1000, function()
    return #fake.calls == 1
  end)
  has(fake.calls[1].body, { model = "m1", seed = 7 })
end

---The complete adapter from doc/configure/custom-adapters.mdx
local function echo(seen)
  return {
    type = "http",
    model = "echo-1",
    connect = function(opts)
      seen.connect = opts
      return {
        request = function(_, request_opts)
          seen.request = request_opts.request
          vim.schedule(function()
            request_opts.emit({ type = "text", text = request_opts.request.content[1].text })
            request_opts.emit({ type = "done" })
          end)
        end,
        close = function()
          seen.closed = true
        end,
      }
    end,
  }
end

T["a complete adapter still connects, and its session can be saved and resumed"] = function()
  local seen = {}
  agentsdk.setup({ adapters = { echo = echo(seen) } })
  local adapter = sdk.adapter("echo")
  local session = sdk.session({ adapter = adapter, save = true, system_prompt = "Be brief" })
  has(session:prompt({ content = "hi" }):wait(1000), { text = "hi" })
  has(seen.connect, { adapter = { name = "echo" }, model = "echo-1", system_prompt = "Be brief" })
  has(
    seen.request,
    { content = { { type = "text", text = "hi" } }, messages = { { role = "user" } }, model = "echo-1" }
  )
  session:close()
  eq(seen.closed, true)

  local past = run(function()
    return (sdk.past_sessions(adapter))
  end)
  -- The save runs in the background, so it may not be listed yet
  vim.wait(1000, function()
    past = run(function()
      return (sdk.past_sessions(adapter))
    end)
    return #past == 1
  end)
  has(past, { { title = "hi" } })
end

T["a session saved by 0.1 can still be resumed"] = function()
  agentsdk.setup({ adapters = { old = echo({}) } })
  local cwd = vim.fn.getcwd()
  -- The file as 0.1 wrote it, in the folder it chose
  local dir = vim.fs.joinpath(vim.g.agentsdk_test_sessions, vim.fn.sha256(cwd .. "\nold"))
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({
    vim.json.encode({
      adapter = "old",
      cwd = cwd,
      title = "Read a.lua",
      updated_at = "2026-12-01T10:00:00Z",
      version = 1,
    }),
    '[{"role":"user","content":"Read a.lua"},'
      .. '{"role":"llm","content":"","reasoning":{"content":"hmm"},"tools":{"calls":[{"id":"t1","type":"function",'
      .. '"function":{"name":"read_file","arguments":"{\\"path\\":\\"a.lua\\"}"}}]}},'
      .. '{"role":"tool","content":"local M = {}","tools":{"call_id":"t1"}},'
      .. '{"role":"llm","content":"It is empty"}]',
  }, vim.fs.joinpath(dir, "abc123.json"))

  local adapter = sdk.adapter("old")
  has(
    run(function()
      return (sdk.past_sessions(adapter))
    end),
    { { id = "abc123", title = "Read a.lua", updated_at = "2026-12-01T10:00:00Z" } }
  )
  local log, on = recorder({ tool_call = function() end })
  sdk.session({ adapter = adapter, on = on }):resume({ id = "abc123" }):wait(1000)
  has(log, {
    { "prompt", { prompt = "Read a.lua" } },
    { "reasoning", { text = "hmm" } },
    { "tool_call", { id = "t1", name = "read_file", arguments = { path = "a.lua" }, needs_result = false } },
    { "tool_update", { id = "t1", status = "completed", output = "local M = {}" } },
    { "text", { text = "It is empty" } },
    { "done", { text = "It is empty" } },
  })
end

T["sdk.log takes entries"] = function()
  sdk.log.debug("contract", { ok = true })
  eq(type(sdk.log.error), "function")
end

return T
