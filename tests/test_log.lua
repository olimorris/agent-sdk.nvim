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
