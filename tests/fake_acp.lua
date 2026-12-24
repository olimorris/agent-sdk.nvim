local acp = require("agentsdk.acp")

local M = {}

local MODEL_OPTION = {
  id = "model",
  category = "model",
  type = "select",
  currentValue = "opus",
  options = { { value = "opus", name = "Opus" }, { value = "sonnet", name = "Sonnet" } },
}

local MODE_OPTION = {
  id = "mode",
  category = "mode",
  type = "select",
  currentValue = "auto",
  options = { { value = "default", name = "Manual" }, { value = "auto", name = "Auto" } },
}

---Fake an agent that hands each session/prompt to `agent.on_prompt`
function M.install()
  local original = acp.system
  local agent = {
    spawns = {},
    sent = {},
    system_prompt = true,
    silent = {},
    config_options = { MODEL_OPTION, MODE_OPTION },
  }

  local function reply(message)
    message.jsonrpc = "2.0"
    agent.stdout(nil, vim.json.encode(message) .. "\n")
  end

  function agent.send(message)
    vim.schedule(function()
      reply(message)
    end)
  end

  function agent.update(session_update)
    agent.send({
      method = "session/update",
      params = { sessionId = "s1", update = session_update },
    })
  end

  function agent.methods(name)
    return vim.tbl_filter(function(message)
      return message.method == name
    end, agent.sent)
  end

  function agent.exit(code, stderr)
    vim.schedule(function()
      if stderr then
        agent.stderr(nil, stderr)
      end
      agent.on_exit({ code = code, signal = 0 })
    end)
  end

  ---Every session starts from the test's options, whatever an earlier one changed
  local function start_options()
    agent.current_options = agent.config_options
    return agent.current_options
  end

  local function handle(message)
    agent.sent[#agent.sent + 1] = message
    local method = message.method
    if agent.silent[method] then
      return
    elseif method == "initialize" then
      agent.send({
        id = message.id,
        result = {
          protocolVersion = 1,
          agentCapabilities = {
            loadSession = agent.past ~= nil,
            mcpCapabilities = agent.mcp_capabilities,
            sessionCapabilities = {
              list = agent.pages and vim.empty_dict() or nil,
              systemPrompt = agent.system_prompt and { mode = {} } or nil,
            },
          },
          authMethods = agent.auth_methods or {},
        },
      })
    elseif method == "authenticate" then
      agent.send({ id = message.id, result = {} })
    elseif method == "session/new" and agent.session_new_error then
      agent.send({ id = message.id, error = { code = -32000, message = agent.session_new_error } })
    elseif method == "session/new" then
      agent.send({ id = message.id, result = { sessionId = "s1", configOptions = start_options() } })
    elseif method == "session/list" then
      agent.send({ id = message.id, result = agent.pages[message.params.cursor or "first"] })
    elseif method == "session/load" and agent.load_error then
      agent.send({ id = message.id, error = { code = -32002, message = agent.load_error } })
    elseif method == "session/load" then
      for _, session_update in ipairs(agent.past) do
        agent.update(session_update)
      end
      agent.send({ id = message.id, result = { configOptions = start_options() } })
    elseif method == "session/set_config_option" and agent.set_option_error then
      agent.send({ id = message.id, error = { code = -32602, message = agent.set_option_error } })
    elseif method == "session/set_config_option" then
      local updated = vim.deepcopy(agent.current_options)
      for _, option in ipairs(updated) do
        if option.id == message.params.configId then
          option.currentValue = message.params.value
        end
      end
      -- Lets a test change other options along with this one
      agent.current_options = agent.on_set_option and agent.on_set_option(updated, message.params) or updated
      agent.send({ id = message.id, result = { configOptions = agent.current_options } })
    elseif method == "session/prompt" and agent.on_prompt then
      vim.schedule(function()
        agent.on_prompt(message)
      end)
    end
  end

  acp.system = function(cmd, opts, on_exit)
    if cmd[1] == "missing-agent" then
      error("ENOENT: no such file or directory", 0)
    end
    agent.spawns[#agent.spawns + 1] = { cmd = cmd, opts = opts }
    agent.stdout = opts.stdout
    agent.stderr = opts.stderr
    agent.on_exit = on_exit
    local job = {}
    local partial = ""
    function job:write(data)
      partial = partial .. data
      while true do
        local newline = partial:find("\n", 1, true)
        if not newline then
          break
        end
        local line = partial:sub(1, newline - 1)
        partial = partial:sub(newline + 1)
        handle(vim.json.decode(line))
      end
    end
    -- vim.system's close() sends SIGTERM first
    function job:close()
      self.killed = "sigterm"
    end
    agent.job = job
    return job
  end

  function agent.restore()
    acp.system = original
  end

  return agent
end

return M
