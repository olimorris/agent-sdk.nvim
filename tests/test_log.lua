local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_acp = dofile("tests/fake_acp.lua")

local eq = MiniTest.expect.equality

local log = require("agentsdk.log")
local entries, agent

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      entries = {}
      vim.log.set_format_func(log, function(min_level, level, ...)
        if level >= min_level then
          entries[#entries + 1] = { level = level, args = { ... } }
        end
      end)
      agent = fake_acp.install()
    end,
    post_case = function()
      agent.restore()
      vim.log.set_level(log, vim.log.levels.OFF)
    end,
  },
})

local function messages(level)
  return vim
    .iter(entries)
    :filter(function(entry)
      return entry.level == level
    end)
    :map(function(entry)
      return entry.args[1]
    end)
    :totable()
end

T["log_level takes a name or a vim.log.levels value"] = function()
  agentsdk.setup({ log_level = "debug" })
  eq(vim.log.get_level(log), vim.log.levels.DEBUG)
  agentsdk.setup({ log_level = vim.log.levels.ERROR })
  eq(vim.log.get_level(log), vim.log.levels.ERROR)
end

T["an unknown log_level is returned as an error"] = function()
  local ok, err = agentsdk.setup({ log_level = "loud" })
  eq(ok, false)
  eq(err, 'AgentSDK: log_level "loud" isn\'t one of trace, debug, info, warn, error or off')
end

T["at debug, ACP messages are logged both ways"] = function()
  agentsdk.setup({
    adapters = { agent = { base = "acp", commands = { default = { "some-agent" } } } },
    log_level = "debug",
  })
  agent.on_prompt = function(message)
    agent.send({ id = message.id, result = { stopReason = "end_turn" } })
  end
  sdk.session({ adapter = sdk.adapter("agent") }):prompt({ content = "hi" }):wait(1000)

  local function logged(level, match)
    return vim.iter(entries):any(function(entry)
      return entry.level == level
        and vim.iter(entry.args):any(function(arg)
          return type(arg) == "table" and match(arg)
        end)
    end)
  end
  eq(
    logged(vim.log.levels.DEBUG, function(message)
      return message.method == "session/prompt"
    end),
    true
  )
  eq(
    logged(vim.log.levels.DEBUG, function(message)
      return vim.tbl_get(message, "result", "stopReason") == "end_turn"
    end),
    true
  )
  eq(
    logged(vim.log.levels.INFO, function(command)
      return vim.deep_equal(command, { "some-agent" })
    end),
    true
  )
end

T["MCP servers' credentials"] = MiniTest.new_set({ parametrize = { { "session/new" }, { "session/load" } } })

T["MCP servers' credentials"]["reach the agent, and only the servers' names are logged"] = function(method)
  local command = vim.fn.exepath(vim.v.progpath)
  local mine = {
    name = "mine",
    command = "mine",
    args = { "--key", "secret-in-args" },
    env = { { name = "TOKEN", value = "secret-in-defaults" } },
  }
  agentsdk.setup({
    adapters = {
      agent = { base = "acp", commands = { default = { "some-agent" } }, defaults = { mcpServers = { mine } } },
    },
    log_level = "trace",
    mcp_servers = { db = { command = { vim.v.progpath, "--serve" }, env = { TOKEN = "secret-in-setup" } } },
  })
  agent.on_prompt = function(message)
    agent.send({ id = message.id, result = { stopReason = "end_turn" } })
  end
  local session = sdk.session({ adapter = sdk.adapter("agent"), mcp_servers = { "db" } })
  if method == "session/load" then
    agent.past = {}
    session:resume({ id = "s1" }):wait(1000)
  else
    session:prompt({ content = "hi" }):wait(1000)
  end

  local received = agent.methods(method)
  eq(#received, 1)
  eq(received[1].params.mcpServers, {
    { name = "db", command = command, args = { "--serve" }, env = { { name = "TOKEN", value = "secret-in-setup" } } },
    mine,
  })

  local everything = vim.inspect(entries)
  for _, secret in ipairs({ "secret-in-args", "secret-in-defaults", "secret-in-setup" }) do
    eq(everything:find(secret, 1, true), nil)
  end

  local logged = vim
    .iter(entries)
    :map(function(entry)
      return entry.args[2]
    end)
    :filter(function(message)
      return type(message) == "table" and message.method == method
    end)
    :totable()
  local expected = vim.deepcopy(received[1])
  expected.params.mcpServers = { { name = "db" }, { name = "mine" } }
  eq(logged, { expected })
end

T["a credential in the command reaches the agent, not the log"] = function()
  local command = { "some-agent", "--key=${token}" }
  agentsdk.setup({
    adapters = {
      agent = { base = "acp", commands = { default = command }, env = { token = "cmd:printf dummy-key" } },
    },
    log_level = "trace",
  })
  agent.on_prompt = function(message)
    agent.send({ id = message.id, result = { stopReason = "end_turn" } })
  end
  sdk.session({ adapter = sdk.adapter("agent") }):prompt({ content = "hi" }):wait(1000)

  eq(agent.spawns[1].cmd, { "some-agent", "--key=dummy-key" })
  eq(vim.inspect(entries):find("dummy-key", 1, true), nil)
  local started = vim.tbl_filter(function(entry)
    return entry.args[1] == "agent started"
  end, entries)
  eq(started, { { level = vim.log.levels.INFO, args = { "agent started", command } } })
end

T["MCP servers' credentials"]["filled in from the adapter's env aren't logged, and a name is sent as written"] = function(
  method
)
  agentsdk.setup({
    adapters = {
      agent = {
        base = "acp",
        commands = { default = { "some-agent" } },
        defaults = {
          mcpServers = {
            {
              name = "mine-${token}",
              command = "mine",
              args = { "--key=${token}" },
              env = { { name = "TOKEN", value = "${token}" } },
            },
            { name = "plain", command = "plain" },
          },
        },
        env = { token = "cmd:printf 'filled-%s' secret" },
      },
    },
    log_level = "trace",
  })
  agent.on_prompt = function(message)
    agent.send({ id = message.id, result = { stopReason = "end_turn" } })
  end
  local session = sdk.session({ adapter = sdk.adapter("agent") })
  if method == "session/load" then
    agent.past = {}
    session:resume({ id = "s1" }):wait(1000)
  else
    session:prompt({ content = "hi" }):wait(1000)
  end

  local received = agent.methods(method)
  eq(#received, 1)
  eq(received[1].params.mcpServers[1], {
    name = "mine-${token}",
    command = "mine",
    args = { "--key=filled-secret" },
    env = { { name = "TOKEN", value = "filled-secret" } },
  })
  eq(vim.inspect(entries):find("filled-secret", 1, true), nil)

  local logged = vim.iter(entries):find(function(entry)
    return type(entry.args[2]) == "table" and entry.args[2].method == method
  end)
  eq(logged.args[2].params.mcpServers, { { name = "mine-${token}" }, { name = "plain" } })
end

T["a failed prompt is logged as an error, and nothing below warn by default"] = function()
  agentsdk.setup({ adapters = { agent = { base = "acp" } }, log_level = "warn" })
  sdk.session({ adapter = sdk.adapter("agent") }):prompt({ content = "hi" }):wait(1000)

  eq(#messages(vim.log.levels.DEBUG), 0)
  local errors = vim.tbl_filter(function(entry)
    return entry.level == vim.log.levels.ERROR
  end, entries)
  eq(#errors, 1)
  eq(errors[1].args[1], "agent")
  eq(errors[1].args[2]:find("has no command", 1, true) ~= nil, true)
end

return T
