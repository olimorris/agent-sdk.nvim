--=============================================================================
-- What AgentSDK 0.2 added to what 0.1 promised. See doc/reference/versions.mdx
--
-- FROZEN once 0.2 is released. If a test here fails, fix the SDK, not the test.
-- Tests can be added, but never changed or removed while 0.2 is supported.
-- They use only what the docs promise, and the fakes in tests/, which can change
-- underneath as the SDK's internals do
--=============================================================================
local agentsdk = require("agentsdk")
local fake_acp = dofile("tests/fake_acp.lua")
local fake_http = dofile("tests/fake_http.lua")
-- scripts/minimal_init.lua lets this through before 0.2 is released
local sdk = agentsdk.use({ plugin = "contract", version = "0.2" })

local eq = MiniTest.expect.equality

---Set up each transport, with what a test needs to see how often the SDK connected
local TRANSPORTS = {
  acp = function()
    local agent = fake_acp.install()
    MiniTest.finally(agent.restore)
    agent.mcp_capabilities = { acp = true }
    agent.on_prompt = function(message)
      agent.send({ id = message.id, result = { stopReason = "end_turn" } })
    end
    agentsdk.setup({ adapters = { mine = { base = "acp", commands = { default = { "some-agent" } } } } })
    return {
      connects = function()
        return { #agent.spawns, #agent.methods("session/new") }
      end,
      fail = function()
        agent.session_new_error = "Overloaded"
      end,
      models = { "opus", "sonnet" },
      once = { 1, 1 },
      prompts = function()
        return #agent.methods("session/prompt")
      end,
      recover = function()
        agent.session_new_error = nil
      end,
    }
  end,
  http = function()
    local fake = fake_http.install()
    MiniTest.finally(fake.restore)
    fake.on_get = function(call)
      fake_http.deliver(call, '{"data":[{"id":"b"},{"id":"a"}]}')
    end
    fake.on_call = function(call)
      fake_http.deliver(call, fake_http.read("tests/stubs/openai_streaming.txt"))
    end
    agentsdk.setup({ adapters = { mine = { base = "openai", env = { api_key = "cmd:printf key" } } } })
    return {
      connects = function()
        return { #fake.gets }
      end,
      models = { "a", "b" },
      once = { 1 },
      prompts = function()
        return #fake.calls
      end,
    }
  end,
}

---Start a session that records every handler's call
local function start()
  local log = {}
  local on = {}
  for _, name in ipairs({ "prompt", "text", "reasoning", "usage", "tool_update", "done", "error" }) do
    on[name] = function()
      log[#log + 1] = name
    end
  end
  return sdk.session({ adapter = assert(sdk.adapter("mine")), on = on }), log
end

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      agentsdk.setup({})
    end,
  },
})

local both = MiniTest.new_set({ parametrize = { { "http" }, { "acp" } } })
T["on both transports"] = both

both["session:connect() connects with no prompt, and fills in the capabilities"] = function(kind)
  local transport = TRANSPORTS[kind]()
  local session, log = start()
  local ok, err = session:connect():wait(1000)

  eq({ ok, err }, { true, nil })
  eq(session.adapter.capabilities.models, transport.models)
  eq(session.adapter.capabilities.tools, true)
  eq({ transport.connects(), transport.prompts() }, { transport.once, 0 })
  eq({ log, session.messages }, { {}, {} })
end

both["the first prompt uses the connection, and connecting again is harmless"] = function(kind)
  local transport = TRANSPORTS[kind]()
  local session = start()
  session:connect()
  local reply = session:prompt({ content = "hi" }):wait(1000)
  eq(type(reply), "table")
  eq(session:connect():wait(1000), true)
  eq({ transport.connects(), transport.prompts() }, { transport.once, 1 })
end

both["session:close() while connecting finishes the task with nil and a message"] = function(kind)
  TRANSPORTS[kind]()
  local session = start()
  local task = session:connect()
  session:close()
  local ok, err = task:wait(1000)
  eq({ ok, type(err) }, { nil, "string" })
  MiniTest.expect.error(function()
    session:connect()
  end)
end

both["a connected session can't resume a past one"] = function(kind)
  TRANSPORTS[kind]()
  local session = start()
  session:connect():wait(1000)
  MiniTest.expect.error(function()
    session:resume({ id = "past" })
  end)
end

T["over HTTP, a failed model fetch still connects"] = function()
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  agentsdk.setup({ adapters = { mine = { base = "openai", env = { api_key = "cmd:printf key" } } } })
  local session = start()
  local before = vim.deepcopy(session.adapter.capabilities.models)
  eq(session:connect():wait(1000), true)
  eq(session.adapter.capabilities.models, before)
end

T["on ACP, a failed connect returns nil and a message, and the next prompt tries again"] = function()
  local transport = TRANSPORTS.acp()
  transport.fail()
  local session, log = start()
  local ok, err = session:connect():wait(1000)
  eq({ ok, type(err), log }, { nil, "string", {} })

  transport.recover()
  eq(type(session:prompt({ content = "hi" }):wait(1000)), "table")
end

T["a complete adapter's connection:open() runs on connect, and is optional"] = function()
  local result = { true }
  local opened = 0
  local function echo(open)
    return {
      type = "http",
      connect = function()
        return { close = function() end, open = open, request = function() end }
      end,
    }
  end
  local function connect(open)
    agentsdk.setup({ adapters = { mine = echo(open) } })
    return start():connect():wait(1000)
  end
  local function open()
    opened = opened + 1
    return result[1], result[2]
  end

  eq({ connect(nil), connect(open), opened }, { true, true, 1 })
  result = { nil, "no network" }
  eq({ connect(open) }, { nil, "no network" })
end

--=============================================================================
-- Adapters that need no setup
--=============================================================================

local no_setup = MiniTest.new_set({
  parametrize = { { "anthropic" }, { "copilot" }, { "gemini" }, { "openai" }, { "openai_responses" } },
})
T["with no setup"] = no_setup

no_setup["sdk.adapter() returns the adapter"] = function(name)
  agentsdk.setup({})
  local adapter = assert(sdk.adapter(name))
  eq({ adapter.name, adapter.type, adapter.capabilities.tools }, { name, "http", true })
end

no_setup["the user's config wins, even when it's invalid"] = function(name)
  agentsdk.setup({ adapters = { [name] = { base = "acp", commands = { default = { "some-agent" } } } } })
  eq(assert(sdk.adapter(name)).type, "acp")

  agentsdk.setup({ adapters = { [name] = { base = "missing" } } })
  local adapter, err = sdk.adapter(name)
  eq({ adapter, type(err) }, { nil, "string" })
end

no_setup["the adapter is a copy the plugin can change"] = function(name)
  agentsdk.setup({})
  local first = assert(sdk.adapter(name))
  local url = first.url
  first.url = "https://example.com"
  first.headers.contract = "changed"
  local second = assert(sdk.adapter(name))
  eq({ second.url, second.headers.contract }, { url, nil })
end

T["acp needs the user's config"] = function()
  agentsdk.setup({})
  local adapter, err = sdk.adapter("acp")
  eq({ adapter, type(err) }, { nil, "string" })
end

--=============================================================================
-- Listing adapters
--=============================================================================

T["sdk.adapters() lists the adapters that need no setup"] = function()
  agentsdk.setup({})
  local entries = sdk.adapters()
  eq(entries, {
    { name = "anthropic", formatted_name = "Anthropic", type = "http", source = "sdk" },
    { name = "copilot", formatted_name = "Copilot", type = "http", source = "sdk" },
    { name = "gemini", formatted_name = "Gemini", type = "http", source = "sdk" },
    { name = "openai", formatted_name = "OpenAI", type = "http", source = "sdk" },
    { name = "openai_responses", formatted_name = "OpenAI Responses", type = "http", source = "sdk" },
  })
  for _, entry in ipairs(entries) do
    eq(assert(sdk.adapter(entry.name)).type, entry.type)
  end
end

T["sdk.adapters() lists the user's adapters first, and a reused name once"] = function()
  agentsdk.setup({
    adapters = {
      deepseek = { base = "openai" },
      claude_code = { base = "acp", commands = { default = { "some-agent" } }, formatted_name = "Claude Code" },
      anthropic = { base = "anthropic" },
    },
  })
  local entries = sdk.adapters()
  eq(vim.list_slice(entries, 1, 3), {
    { name = "anthropic", formatted_name = "anthropic", type = "http", source = "user" },
    { name = "claude_code", formatted_name = "Claude Code", type = "acp", source = "user" },
    { name = "deepseek", formatted_name = "deepseek", type = "http", source = "user" },
  })
  local rest = {}
  for i = 4, #entries do
    eq(entries[i].source, "sdk")
    rest[#rest + 1] = entries[i].name
  end
  eq(rest, { "copilot", "gemini", "openai", "openai_responses" })
end

T["sdk.adapters() leaves out a broken adapter, and sdk.adapter() returns its error"] = function()
  for _, broken in ipairs({ { base = "missing" }, 1, false }) do
    agentsdk.setup({ adapters = { broken = broken, mine = { base = "openai" } } })
    local names = {}
    for _, entry in ipairs(sdk.adapters()) do
      names[#names + 1] = entry.name
    end
    eq(names, { "mine", "anthropic", "copilot", "gemini", "openai", "openai_responses" })
    local adapter, err = sdk.adapter("broken")
    eq({ adapter, type(err) }, { nil, "string" })
  end
end

T["sdk.adapters() starts no agent, sends no request and reads no credentials"] = function()
  local agent = fake_acp.install()
  MiniTest.finally(agent.restore)
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  local reads = 0
  local env = {
    api_key = function()
      reads = reads + 1
      return "key"
    end,
  }
  agentsdk.setup({
    adapters = {
      agent = { base = "acp", commands = { default = { "some-agent" } }, env = env },
      api = { base = "openai", env = env },
    },
  })
  local entries = sdk.adapters()
  -- Anything it had scheduled would run here
  vim.wait(20)
  eq({ entries[1].name, entries[2].name }, { "agent", "api" })
  eq({ #agent.spawns, #fake.gets, #fake.calls, reads }, { 0, 0, 0, 0 })

  -- The same adapter does read it for a prompt, so the count above means something
  local session = sdk.session({ adapter = assert(sdk.adapter("api")), on = {} })
  session:connect():wait(1000)
  MiniTest.expect.no_equality(reads, 0)
end

--=============================================================================
-- Session options
--=============================================================================

---Set up an adapter whose session has a model and a thought level on either transport
local OPTIONS = {
  acp = function()
    local agent = fake_acp.install()
    MiniTest.finally(agent.restore)
    agent.config_options = {
      {
        id = "agent-model",
        name = "Model",
        category = "model",
        type = "select",
        currentValue = "opus",
        options = {
          { group = "big", name = "Big", options = { { value = "opus", name = "Opus" } } },
          { group = "small", name = "Small", options = { { value = "haiku", name = "haiku" } } },
        },
      },
      {
        id = "agent-effort",
        name = "Thought level",
        category = "thought_level",
        type = "select",
        currentValue = "default",
        options = { { value = "default", name = "default" }, { value = "high", name = "high" } },
      },
    }
    agent.on_prompt = function(message)
      agent.send({ id = message.id, result = { stopReason = "end_turn" } })
    end
    agentsdk.setup({ adapters = { mine = { base = "acp", commands = { default = { "some-agent" } } } } })
    return function()
      local current = {}
      for _, option in ipairs(agent.current_options) do
        current[option.category] = option.currentValue
      end
      return { current.model, current.thought_level }
    end
  end,
  http = function()
    local fake = fake_http.install()
    MiniTest.finally(fake.restore)
    fake.on_call = function(call)
      fake_http.deliver(call, fake_http.read("tests/stubs/openai_streaming.txt"))
    end
    agentsdk.setup({
      adapters = {
        mine = {
          base = "openai",
          env = { api_key = "cmd:printf key" },
          parameters = { model = "opus" },
          models = {
            haiku = { opts = { can_reason = true } },
            opus = { formatted_name = "Opus", opts = { can_reason = true } },
          },
          thought_levels = { "default", "high" },
        },
      },
    })
    return function()
      local body = fake.calls[#fake.calls].body
      return { body.model, body.reasoning_effort or "default" }
    end
  end,
}

---Start a session that records each list its options handler gets
local function start_with_options()
  local session, heard = nil, {}
  session = sdk.session({
    adapter = assert(sdk.adapter("mine")),
    on = {
      options = function(data)
        eq(session.options, data.options)
        heard[#heard + 1] = data.options
      end,
    },
  })
  return session, heard
end

---The options' values by id
local function values(options)
  local found = {}
  for _, option in ipairs(options) do
    found[option.id] = option.value
  end
  return found
end

both["session.options lists the choices once the first prompt connects, and on.options hears it"] = function(kind)
  OPTIONS[kind]()
  local session, heard = start_with_options()
  eq(session.options, {})
  session:prompt({ content = "hi" }):wait(1000)

  local model, level = session.options[1], session.options[2]
  eq({ model.id, model.name, model.value }, { "model", "Model", "opus" })
  table.sort(model.choices, function(a, b)
    return a.value < b.value
  end)
  eq(model.choices, { { value = "haiku", name = "haiku" }, { value = "opus", name = "Opus" } })
  eq({ level.id, level.name, level.value }, { "thought_level", "Thought level", "default" })
  eq(level.choices, { { value = "default", name = "default" }, { value = "high", name = "high" } })
  eq(#heard, 1)
end

both["session:connect() makes the options known too"] = function(kind)
  OPTIONS[kind]()
  local session, heard = start_with_options()
  session:connect():wait(1000)
  eq({ values(session.options), #heard }, { { model = "opus", thought_level = "default" }, 1 })
end

both["session:set_option() changes the options, the session's field and the next prompt"] = function(kind)
  local used = OPTIONS[kind]()
  local session, heard = start_with_options()
  session:prompt({ content = "hi" }):wait(1000)

  local ok, err = session:set_option({ id = "model", value = "haiku" }):wait(1000)
  eq({ ok, err }, { true, nil })
  eq({ values(session.options).model, session.model, #heard }, { "haiku", "haiku", 2 })
  eq(session:set_option({ id = "model", value = "haiku" }):wait(1000), true)
  eq(#heard, 2)

  -- Sent straight after the call, without waiting for it
  session:set_option({ id = "thought_level", value = "high" })
  session:prompt({ content = "again" }):wait(1000)
  eq(used(), { "haiku", "high" })
  eq({ values(session.options).thought_level, session.thought_level, #heard }, { "high", "high", 3 })
end

both["session:set_option() returns false and a message when it can't change the option"] = function(kind)
  OPTIONS[kind]()
  local session, heard = start_with_options()
  local ok, err = session:set_option({ id = "model", value = "haiku" }):wait(1000)
  eq({ ok, type(err), session.options }, { false, "string", {} })

  session:prompt({ content = "hi" }):wait(1000)
  local before = vim.deepcopy(session.options)
  ok, err = session:set_option({ id = "missing", value = "haiku" }):wait(1000)
  eq({ ok, type(err), session.options, #heard }, { false, "string", before, 1 })
end

both["session:set_option() raises during a reply and once the session is closed"] = function(kind)
  OPTIONS[kind]()
  local session = start_with_options()
  local function change()
    session:set_option({ id = "model", value = "haiku" })
  end
  local task = session:prompt({ content = "hi" })
  MiniTest.expect.error(change)
  task:wait(1000)
  session:close()
  MiniTest.expect.error(change)
end

T["on ACP, a value the agent doesn't offer changes nothing"] = function()
  OPTIONS.acp()
  local session, heard = start_with_options()
  session:prompt({ content = "hi" }):wait(1000)
  local ok, err = session:set_option({ id = "model", value = "gpt" }):wait(1000)
  eq({ ok, type(err), values(session.options).model, session.model, #heard }, { false, "string", "opus", nil, 1 })
end

T["on ACP, on.options hears what the agent changes itself, during and between prompts"] = function()
  local agent = fake_acp.install()
  MiniTest.finally(agent.restore)
  agentsdk.setup({ adapters = { mine = { base = "acp", commands = { default = { "some-agent" } } } } })
  local function change(value)
    local options = vim.deepcopy(agent.config_options)
    options[2].currentValue = value
    agent.update({ sessionUpdate = "config_option_update", configOptions = options })
  end
  agent.on_prompt = function(message)
    change("default")
    agent.send({ id = message.id, result = { stopReason = "end_turn" } })
  end

  local session, heard = start_with_options()
  session:prompt({ content = "hi" }):wait(1000)
  eq({ #heard, values(session.options).mode }, { 2, "default" })
  change("default")
  change("auto")
  vim.wait(1000, function()
    return #heard > 2
  end)
  eq({ #heard, values(session.options).mode }, { 3, "auto" })
end

T["over HTTP, on.options hears the fetched models, and any model can be set"] = function()
  TRANSPORTS.http()
  local session, heard = start_with_options()
  session:connect():wait(1000)
  eq(#heard, 2)
  eq(session.options[1].choices, { { value = "a", name = "a" }, { value = "b", name = "b" } })
  eq(session:set_option({ id = "model", value = "unlisted" }):wait(1000), true)
  eq({ values(session.options).model, session.model }, { "unlisted", "unlisted" })
end

---Record what each handler for the session's own details receives
local function watch()
  local seen, on = {}, {}
  for _, name in ipairs({ "available_commands", "title", "context_usage" }) do
    on[name] = function(data)
      seen[#seen + 1] = { name, data }
    end
  end
  return seen, on
end

T["on ACP, an agent's commands, title and context usage arrive with no prompt"] = function()
  local agent = fake_acp.install()
  MiniTest.finally(agent.restore)
  agentsdk.setup({ adapters = { mine = { base = "acp", commands = { default = { "some-agent" } } } } })
  local seen, on = watch()
  local session = sdk.session({ adapter = assert(sdk.adapter("mine")), on = on })
  eq({ session.available_commands, session.title, session.context_usage }, { {}, nil, nil })

  session:connect():wait(1000)
  agent.update({
    sessionUpdate = "available_commands_update",
    availableCommands = {
      { name = "plan", description = "Plan a change", input = { hint = "what to plan" } },
      { name = "clear", description = "Start again" },
    },
  })
  agent.update({ sessionUpdate = "session_info_update", title = "Fix auth" })
  agent.update({ sessionUpdate = "usage_update", used = 1200, size = 200000 })
  agent.update({ sessionUpdate = "session_info_update", title = vim.NIL })
  vim.wait(1000, function()
    return #seen == 4
  end)

  eq(
    vim.tbl_map(function(entry)
      return entry[1]
    end, seen),
    { "available_commands", "title", "context_usage", "title" }
  )
  local plan, clear = unpack(seen[1][2].available_commands)
  eq({ plan.name, plan.description, plan.input.hint }, { "plan", "Plan a change", "what to plan" })
  eq({ clear.name, clear.input }, { "clear", nil })
  eq({ seen[2][2].title, seen[4][2].title }, { "Fix auth", nil })
  eq({ seen[3][2].used, seen[3][2].context_window }, { 1200, 200000 })

  eq(session.available_commands[1].name, "plan")
  eq(session.title, nil)
  eq({ session.context_usage.used, session.context_usage.context_window }, { 1200, 200000 })
end

T["over HTTP, the title is the first prompt's first line, and context usage the latest request's"] = function()
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  fake.on_call = function(call)
    fake_http.deliver(call, fake_http.read("tests/stubs/openai_streaming.txt"))
  end
  agentsdk.setup({
    adapters = {
      mine = {
        base = "openai",
        env = { api_key = "cmd:printf key" },
        models = { known = { meta = { context_window = 128000 } }, unknown = {} },
      },
    },
  })
  for model, context_window in pairs({ known = 128000, unknown = false }) do
    local seen, on = watch()
    local session = sdk.session({ adapter = assert(sdk.adapter("mine")), model = model, on = on })
    session:prompt({ content = "Fix the login bug\nIt fails" }):wait(1000)

    eq({ seen[1][1], seen[1][2].title }, { "title", "Fix the login bug" })
    eq({ seen[2][1], seen[2][2].used }, { "context_usage", 412 })
    eq(seen[2][2].context_window or false, context_window)
    eq({ #seen, session.title, session.context_usage.used }, { 2, "Fix the login bug", 412 })
    eq(session.available_commands, {})
  end
end

both["a prompt's handler replaces the session's for a title"] = function(kind)
  agentsdk.setup({
    adapters = {
      mine = require("agentsdk.test").adapter({
        type = kind,
        replies = { { { type = "title", title = "Named" }, { type = "done" } } },
      }),
    },
  })
  local seen, on = watch()
  local titles = {}
  local session = sdk.session({ adapter = assert(sdk.adapter("mine")), on = on })
  session
    :prompt({
      content = "hi",
      on = {
        title = function(data)
          titles[#titles + 1] = data.title
        end,
      },
    })
    :wait(1000)
  eq({ titles[#titles], session.title, seen }, { "Named", "Named", {} })
end

T["a complete adapter can report on its session at any time, through connect's emit"] = function()
  local emit
  agentsdk.setup({
    adapters = {
      mine = {
        type = "acp",
        connect = function(opts)
          emit = opts.emit
          return { close = function() end, request = function() end }
        end,
      },
    },
  })
  local seen, on = watch()
  local session = sdk.session({ adapter = assert(sdk.adapter("mine")), on = on })
  session:connect():wait(1000)
  emit({ type = "context_usage", used = 10, context_window = 100 })
  eq({ #seen, session.context_usage.used, session.context_usage.context_window }, { 1, 10, 100 })
end

return T
