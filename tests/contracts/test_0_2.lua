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

return T
