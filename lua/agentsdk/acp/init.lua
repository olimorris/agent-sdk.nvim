--=============================================================================
-- ACP Connection - Adapted from CodeCompanion's codecompanion/acp/init.lua
--=============================================================================
local METHODS = require("agentsdk.acp.methods")
local Prompt = require("agentsdk.acp.prompt")
local acp_adapter = require("agentsdk.adapters.acp")
local adapter_utils = require("agentsdk.adapters.utils")
local async = require("agentsdk.utils.async")
local log = require("agentsdk.log")
local mcp_servers = require("agentsdk.mcp.servers")
local options = require("agentsdk.acp.config_options")
local tools = require("agentsdk.acp.tools")

---@class agentsdk.ACP.Connection
---@field active_prompt agentsdk.ACP.Prompt|nil
---@field adapter agentsdk.ACPAdapter
---@field agent_info table|nil The agent's `initialize` result
---@field on_change fun(event: table) Called with what the agent says about its session, at any time
---@field on_options fun()|nil Called when the agent changes its options
---@field options table[] The agent's current session config options
---@field resolved agentsdk.ACPAdapter The adapter with its environment variables resolved
---@field serves_tools boolean Whether the agent took the plugin's tools
---@field session_id string|nil
---@field system_prompt string|nil
---@field tools agentsdk.Tool[]
---@field _closed boolean|nil Whether the session has ended, so no agent may start
---@field _exited string|nil Why the agent's process exited after its session started
---@field _idle fun()[] Prompts waiting for a cancelled turn to end
---@field _next_id number
---@field _past { id: string, on_update: fun(update: table) }|nil The past session to reopen
---@field _pending table<number, fun(result: any, err: string|nil)>
---@field _process table|nil
---@field _stderr string[]
---@field _stdout string
---@field _waiting fun(ok: boolean, err: string|nil)[]|nil
---@field _written_names table<string, string> MCP servers' names as the user wrote them, by their filled-in names
local Connection = {}
Connection.__index = Connection

-- Tests replace this so no real agent is started
Connection.system = vim.system

---@class agentsdk.ACP.ConnectionArgs
---@field adapter agentsdk.ACPAdapter
---@field mcp_servers? table<string, agentsdk.MCP.Server>
---@field on_change? fun(event: table)
---@field system_prompt? string
---@field tools? agentsdk.Tool[]

---@param args agentsdk.ACP.ConnectionArgs
---@return agentsdk.ACP.Connection
function Connection.new(args)
  return setmetatable({
    adapter = args.adapter,
    allowed_tools = {},
    mcp_servers = args.mcp_servers or {},
    on_change = args.on_change or function() end,
    resolved = args.adapter,
    options = {},
    serves_tools = false,
    system_prompt = args.system_prompt,
    tools = args.tools or {},
    _next_id = 1,
    _pending = {},
    _idle = {},
    _stderr = {},
    _stdout = "",
    _written_names = {},
  }, Connection)
end

--=============================================================================
-- JSON-RPC over the agent's stdio
--=============================================================================

---Copy a message for the log, keeping only the name of each MCP server
---@param message table
---@param written_names table<string, string>
---@return table
local function loggable(message, written_names)
  local servers = vim.tbl_get(message, "params", "mcpServers")
  if not servers then
    return message
  end
  -- Any other field can hold a credential, and the SDK can't tell which do
  local names = vim.tbl_map(function(server)
    -- A name can have a credential filled in too, so log it as the user wrote it
    return { name = written_names[server.name] or server.name }
  end, servers)
  return vim.tbl_extend("force", message, {
    params = vim.tbl_extend("force", message.params, { mcpServers = names }),
  })
end

---@param message table
---@return boolean
function Connection:write(message)
  if not self._process then
    return false
  end
  message.jsonrpc = "2.0"
  log.debug("acp send", loggable(message, self._written_names))
  return (pcall(self._process.write, self._process, vim.json.encode(message) .. "\n"))
end

---Send a request and call back with its result, or its error message
---@param opts { callback: fun(result: any, err: string|nil), method: string, params: table }
---@return number id
function Connection:send(opts)
  local callback, method, params = opts.callback, opts.method, opts.params
  local id = self._next_id
  self._next_id = id + 1
  self._pending[id] = callback
  if not self:write({ id = id, method = method, params = params }) then
    self._pending[id] = nil
    vim.schedule(function()
      callback(nil, "the agent isn't running")
    end)
  end
  return id
end

---Send a request and yield until its response arrives
---@param opts { method: string, params: table, timeout?: number }
---@return any result, string|nil err
function Connection:request(opts)
  local method, params, timeout = opts.method, opts.params, opts.timeout
  local function send()
    return vim.async.await(function(callback)
      local id = self:send({ callback = callback, method = method, params = params })
      return {
        close = function(_, closed)
          self._pending[id] = nil
          if closed then
            closed()
          end
        end,
      }
    end)
  end
  if not timeout then
    return send()
  end

  local ok, result, err = async.timeout({ func = send, ms = timeout })
  if not ok then
    return nil, ("%s timed out"):format(method)
  end
  return result, err
end

---@param opts { id: number, result: table }
function Connection:respond(opts)
  local id, result = opts.id, opts.result
  self:write({ id = id, result = result })
end

---@param opts { method: string, params: table }
function Connection:notify(opts)
  local method, params = opts.method, opts.params
  self:write({ method = method, params = params })
end

---@param data string
function Connection:on_stdout(data)
  -- A message can arrive split across reads, so only complete lines are parsed
  local lines = vim.split(self._stdout .. data, "\n", { plain = true })
  self._stdout = table.remove(lines)
  for _, line in ipairs(lines) do
    self:dispatch(line)
  end
end

---@param err table
---@return string
local function error_message(err)
  if type(err.data) == "table" and err.data.error then
    return err.data.error
  end
  return err.message or "Unknown error"
end

-- An agent can send `null` for a field it doesn't have
local function text(value)
  return type(value) == "string" and value or nil
end

-- Updates about the session rather than a reply, so they can arrive with no prompt in progress.
-- Each returns nil when the update changes nothing
local SESSION_UPDATES = {
  available_commands_update = function(update)
    if type(update.availableCommands) ~= "table" then
      return nil
    end
    local commands = {}
    for _, command in ipairs(update.availableCommands) do
      if type(command) == "table" and text(command.name) then
        table.insert(commands, {
          description = text(command.description) or "",
          input = type(command.input) == "table" and { hint = text(command.input.hint) } or nil,
          name = command.name,
        })
      end
    end
    return { type = "available_commands", available_commands = commands }
  end,
  session_info_update = function(update)
    -- A `null` title clears it, and a missing one leaves it alone
    if update.title == nil then
      return nil
    end
    return { type = "title", title = text(update.title) }
  end,
  usage_update = function(update)
    if type(update.used) ~= "number" then
      return nil
    end
    -- No context holds nothing, so an agent that sends 0 doesn't know
    local known = type(update.size) == "number" and update.size > 0
    return { type = "context_usage", context_window = known and update.size or nil, used = update.used }
  end,
}

local DISPATCH = {
  [METHODS.SESSION_UPDATE] = function(self, message)
    local update = message.params.update or {}
    local session_update = SESSION_UPDATES[update.sessionUpdate]
    if session_update then
      local event = session_update(update)
      if event then
        self.on_change(event)
      end
    elseif update.sessionUpdate == "config_option_update" then
      self:_keep_options(update)
      -- While the session starts, its options are still being set
      if self.on_options and self:_started() then
        self.on_options()
      end
    elseif self.active_prompt then
      self.active_prompt:on_update(update)
    elseif self._past then
      self._past.on_update(update)
    end
  end,
  [METHODS.SESSION_REQUEST_PERMISSION] = function(self, message)
    if self.active_prompt then
      self.active_prompt:on_permission({ id = message.id, params = message.params })
    else
      self:respond({ id = message.id, result = { outcome = { outcome = "cancelled" } } })
    end
  end,
}

DISPATCH[METHODS.MCP_MESSAGE] = function(self, message)
  local id, params = message.id, message.params
  if id == nil then
    return
  end
  if not self.serves_tools or params.serverId ~= tools.SERVER then
    self:write({ id = id, error = { code = -32002, message = "Unknown server: " .. tostring(params.serverId) } })
  elseif params.method ~= "tools/call" then
    self:respond({ id = id, result = tools.answer({ method = tostring(params.method), tools = self.tools }) })
  elseif type(params.params) ~= "table" then
    self:respond({ id = id, result = { error = { code = -32602, message = "Invalid params" } } })
  elseif self.active_prompt then
    self.active_prompt:on_tool({ id = id, params = params })
  else
    self:respond({ id = id, result = tools.outcome({ content = "No prompt is in progress", is_error = true }) })
  end
end

-- File requests reach the plugin only when the editor advertised the capability
local FILE_REQUESTS = {
  [METHODS.FS_READ_TEXT_FILE] = { handler = "read_file", capability = "readTextFile" },
  [METHODS.FS_WRITE_TEXT_FILE] = { handler = "write_file", capability = "writeTextFile" },
}

for method, file in pairs(FILE_REQUESTS) do
  DISPATCH[method] = function(self, message)
    if self.active_prompt then
      self.active_prompt:on_file({ handler = file.handler, id = message.id, params = message.params })
    else
      self:write({ id = message.id, error = { code = -32603, message = "No prompt is in progress" } })
    end
  end
end

---@param method string
---@return boolean
function Connection:_advertises(method)
  local file = FILE_REQUESTS[method]
  if not file then
    return true
  end
  local capabilities = (self.resolved.initialize or {}).clientCapabilities or {}
  return type(capabilities.fs) == "table" and capabilities.fs[file.capability] == true
end

---@param line string
function Connection:dispatch(line)
  local ok, message = pcall(vim.json.decode, line)
  if not ok or type(message) ~= "table" then
    log.warn("acp unreadable line", line)
    return
  end
  -- Streamed updates arrive once per chunk, so they'd bury everything else at debug
  if message.method == "session/update" then
    log.trace("acp recv", message)
  else
    log.debug("acp recv", message)
  end

  if message.method then
    local handler = self:_advertises(message.method) and DISPATCH[message.method] or nil
    if handler and type(message.params) == "table" then
      handler(self, message)
    elseif message.id ~= nil then
      -- An unanswered request leaves the agent waiting forever
      self:write({
        id = message.id,
        error = handler and { code = -32602, message = "Invalid params" }
          or { code = -32601, message = "Method not found: " .. tostring(message.method) },
      })
    end
  elseif message.id and self._pending[message.id] then
    local callback = self._pending[message.id]
    self._pending[message.id] = nil
    callback(message.result, message.error and error_message(message.error))
  end
end

--=============================================================================
-- The agent's process
--=============================================================================

---Fill in the credentials in the adapter's MCP servers
---@param adapter agentsdk.ACPAdapter
---@return table|nil servers, table<string, string> written_names
local function fill_mcp_servers(adapter)
  local servers, written_names = adapter.defaults.mcpServers, {}
  if type(servers) ~= "table" then
    return adapter_utils.set_env_vars({ adapter = adapter, object = servers }), written_names
  end

  local filled = {}
  for key, server in pairs(servers) do
    if type(server) == "function" then
      server = server(adapter)
    end
    filled[key] = adapter_utils.set_nested_env_vars({ adapter = adapter, object = server })
    if type(server) == "table" and server.name ~= filled[key].name then
      written_names[filled[key].name] = server.name
    end
  end
  return filled, written_names
end

---Copy the adapter and resolve its environment variables
---@return agentsdk.ACPAdapter|nil adapter, string|nil err
function Connection:resolve_adapter()
  local adapter, err = adapter_utils.get_env_vars({ adapter = vim.deepcopy(self.adapter) })
  if not adapter then
    return nil, err
  end
  adapter.defaults = adapter.defaults or {}
  adapter.initialize = adapter_utils.set_env_vars({ adapter = adapter, object = adapter.initialize })
  adapter.defaults.auth_method =
    adapter_utils.set_env_vars({ adapter = adapter, object = adapter.defaults.auth_method })
  adapter.defaults.mcpServers, self._written_names = fill_mcp_servers(adapter)
  local commands = adapter.commands or {}
  local command = commands.selected or commands.default
  if type(command) ~= "table" or #command == 0 then
    return nil,
      ('the adapter %s has no command to start its agent. Set commands.default, e.g. { "claude-agent-acp" }'):format(
        tostring(adapter.name)
      )
  end
  adapter.command = adapter_utils.set_env_vars({ adapter = adapter, object = command })
  return adapter
end

---@return boolean success, string|nil err
function Connection:spawn()
  local adapter, err = self:resolve_adapter()
  if not adapter then
    return false, err
  end
  self.resolved = adapter

  if
    acp_adapter.get_handler({ adapter = adapter, name = "setup" })
    and not acp_adapter.call_handler({ adapter = adapter, name = "setup" })
  then
    return false, "the adapter's setup handler failed"
  end
  -- The session can close while a credential is being read, when there's no process to stop yet
  if self._closed then
    return false, "the agent was stopped"
  end

  self._stdout, self._stderr = "", {}
  local process
  local ok, result = pcall(
    Connection.system,
    adapter.command,
    {
      stdin = true,
      cwd = vim.fn.getcwd(),
      env = adapter.env_replaced or {},
      stdout = vim.schedule_wrap(function(_, data)
        if data then
          self:on_stdout(data)
        end
      end),
      stderr = function(_, data)
        table.insert(self._stderr, data)
        if data then
          log.debug("agent stderr", data)
        end
      end,
    },
    vim.schedule_wrap(function(obj)
      self:on_exit({ code = obj.code, process = process })
    end)
  )

  if not ok then
    return false, ("couldn't start %s: %s"):format(adapter.command[1], result)
  end
  -- Never log the filled-in command: it can hold the user's credentials
  log.info("agent started", adapter.commands.selected or adapter.commands.default)
  process = result
  self._process = process
  return true
end

---Fail everything waiting on the agent and forget its session
---@param message string
function Connection:reset(message)
  local pending, prompt = self._pending, self.active_prompt
  self._process, self.session_id, self.active_prompt, self._pending = nil, nil, nil, {}

  for _, callback in pairs(pending) do
    pcall(callback, nil, message)
  end
  if prompt then
    prompt:fail(message)
  end
  self:_wake()
end

---@param opts { code: number, process: table }
function Connection:on_exit(opts)
  local code, process = opts.code, opts.process
  -- A process stopped by close may exit after its replacement has started
  if process ~= self._process then
    return
  end
  acp_adapter.call_handler({ adapter = self.resolved, args = { code = code }, name = "on_exit" })

  local last = vim.trim(table.concat(self._stderr)):match("([^\n]*)$")
  local message = ("the agent exited with code %s%s"):format(tostring(code), last ~= "" and (": " .. last) or "")
  log.info(message)
  -- A new process would start with none of the agent's history, so the plugin must start a new session.
  -- An agent that's still connecting has none to lose
  if self.session_id and not self._waiting then
    self._exited = message
  end
  self:reset(message)
end

function Connection:close()
  local handle = self._process
  if handle then
    self:reset("the agent was stopped")
    pcall(handle.kill, handle, "sigterm")
  end
end

--=============================================================================
-- The session
--=============================================================================

---Start the agent and its session, once, however many prompts are waiting on it
---@return boolean success, string|nil err
function Connection:open()
  -- First, as the session has an id before the user's options are applied to it
  if self._waiting then
    return vim.async.await(function(callback)
      table.insert(self._waiting, callback)
    end)
  end
  if self.session_id then
    return true
  end
  if self._exited then
    return false, self._exited
  end

  self._waiting = {}
  -- An error must still release the waiters, or every later prompt waits forever
  local ok, success, err = pcall(self._handshake, self)
  if not ok then
    success, err = false, tostring(success)
  end
  if not success then
    self:close()
  end

  local waiting = self._waiting
  self._waiting = nil
  for _, callback in ipairs(waiting) do
    vim.schedule(function()
      callback(success, err)
    end)
  end
  return success, err
end

---@return number milliseconds
function Connection:_timeout()
  return self.resolved.defaults.timeout or 20000
end

---Start the agent and sign in, without starting a session
---@return boolean success, string|nil err
function Connection:_initialize()
  local ok, err = self:spawn()
  if not ok then
    return false, err
  end

  local info
  info, err =
    self:request({ method = METHODS.INITIALIZE, params = self.resolved.initialize, timeout = self:_timeout() })
  if type(info) ~= "table" then
    return false, "the agent couldn't start: " .. (err or "no reply to initialize")
  end
  self.agent_info = info
  self.serves_tools = #self.tools > 0 and tools.supported(info)

  return self:_authenticate()
end

---@return boolean success, string|nil err
function Connection:_handshake()
  local ok, err = self:_initialize()
  if not ok then
    return false, err
  end
  if self._past then
    return self:_load()
  end

  local session
  local servers = self:_mcp_servers()
  local waits = self.serves_tools or next(self.mcp_servers) ~= nil
  session, err = self:request({
    method = METHODS.SESSION_NEW,
    params = {
      cwd = vim.fn.getcwd(),
      mcpServers = servers,
      systemPrompt = self:_system_prompt(),
      -- Codex otherwise starts the first prompt before it has loaded the tools
      _meta = waits and { mcpStartupAwaitTimeoutMs = math.floor(self:_timeout() / 2) } or nil,
    },
    timeout = self:_timeout(),
  })
  if type(session) ~= "table" or not session.sessionId then
    return false, "the agent couldn't start a session: " .. (err or "no session id") .. self:_auth_hint()
  end
  self.session_id = session.sessionId
  self:_keep_options(session)

  return self:_apply_options()
end

---List every MCP server for the session, the plugin's tools included
---@async
---@return table[]
function Connection:_mcp_servers()
  local described = mcp_servers.describe(self.mcp_servers)
  self.allowed_tools = described.allowed
  local servers, named = described.list, {}
  for _, server in ipairs(servers) do
    named[server.name] = true
  end
  -- The plugin's comes first, as `allowed_tools` was written for that one
  for _, server in ipairs(self.resolved.defaults.mcpServers or {}) do
    if not named[server.name] then
      table.insert(servers, server)
    end
  end
  if self.serves_tools then
    servers[#servers + 1] = tools.server()
  end
  return servers
end

---Reopen a past session, which replays its conversation first
---@return boolean success, string|nil err
function Connection:_load()
  local capabilities = self.agent_info.agentCapabilities
  if type(capabilities) ~= "table" or capabilities.loadSession ~= true then
    return false, "the agent can't reopen past sessions"
  end

  local id = self._past.id
  local result, err = self:request({
    method = METHODS.SESSION_LOAD,
    params = {
      cwd = vim.fn.getcwd(),
      mcpServers = self:_mcp_servers(),
      sessionId = id,
      systemPrompt = self:_system_prompt(),
    },
    timeout = self:_timeout(),
  })
  if err then
    return false, ("the agent couldn't reopen the session: %s%s"):format(err, self:_auth_hint())
  end
  self.session_id = id
  self:_keep_options(result)

  return self:_apply_options()
end

-- Stops an agent that never runs out of pages
local MAX_PAST_SESSIONS = 500

---List the sessions the agent kept for the current directory
---@return agentsdk.PastSession[]|nil sessions, string|nil err
function Connection:_list()
  local ok, err = self:_initialize()
  if not ok then
    return nil, err
  end
  local capabilities = self.agent_info.agentCapabilities
  local supported = type(capabilities) == "table" and capabilities.sessionCapabilities
  if type(supported) ~= "table" or type(supported.list) ~= "table" then
    return nil, "the agent can't list its past sessions"
  end

  local sessions, cursor = {}, nil
  repeat
    local page
    page, err = self:request({
      method = METHODS.SESSION_LIST,
      params = { cursor = cursor, cwd = vim.fn.getcwd() },
      timeout = self:_timeout(),
    })
    if type(page) ~= "table" or type(page.sessions) ~= "table" then
      return nil, ("the agent couldn't list its past sessions: %s%s"):format(err or "no sessions", self:_auth_hint())
    end
    for _, session in ipairs(page.sessions) do
      if #sessions < MAX_PAST_SESSIONS then
        table.insert(sessions, {
          id = session.sessionId,
          title = text(session.title),
          updated_at = text(session.updatedAt),
        })
      end
    end
    local previous = cursor
    cursor = text(page.nextCursor)
  until not cursor or cursor == previous or #sessions >= MAX_PAST_SESSIONS

  return sessions
end

---@return string[]
function Connection:_auth_method_ids()
  return vim.tbl_map(function(method)
    return method.id
  end, self.agent_info.authMethods or {})
end

---Point the user at the agent's auth methods when they haven't picked one
---@return string
function Connection:_auth_hint()
  -- An agent that isn't signed in can't start a session
  local ids = self:_auth_method_ids()
  if #ids == 0 or self.resolved.defaults.auth_method then
    return ""
  end
  return (". If the agent needs signing in, give it a credential in env or set defaults.auth_method to one of: %s"):format(
    table.concat(ids, ", ")
  )
end

---Sign in with the adapter's auth handler, or the auth method the user picked
---@return boolean success, string|nil err
function Connection:_authenticate()
  local ids = self:_auth_method_ids()
  if #ids == 0 or acp_adapter.call_handler({ adapter = self.resolved, name = "auth" }) == true then
    return true
  end

  local method_id = self.resolved.defaults.auth_method
  if not method_id then
    -- The agent signs in with what it already has, such as a token in env or its own login
    return true
  end
  if not vim.tbl_contains(ids, method_id) then
    return false, ("the agent doesn't offer the auth method %s, only %s"):format(method_id, table.concat(ids, ", "))
  end

  local _, err =
    self:request({ method = METHODS.AUTHENTICATE, params = { methodId = method_id }, timeout = self:_timeout() })
  if err then
    return false, ("the agent couldn't sign in with %s: %s"):format(method_id, err)
  end
  return true
end

---Build the system prompt, or nil when the agent can't take one
---@return table|nil
function Connection:_system_prompt()
  local capabilities = self.agent_info.agentCapabilities or {}
  local supported = type(capabilities.sessionCapabilities) == "table"
    and type(capabilities.sessionCapabilities.systemPrompt) == "table"
  if not supported or type(self.system_prompt) ~= "string" or self.system_prompt == "" then
    return nil
  end
  return { mode = "append", content = { { type = "text", text = self.system_prompt } } }
end

---Keep the list of options in an agent's message, if it has one
---@param message any
---@return boolean kept
function Connection:_keep_options(message)
  local listed = type(message) == "table" and type(message.configOptions) == "table"
  if listed then
    self.options = message.configOptions
  end
  return listed
end

---Whether the agent's session has started, with the user's options applied
---@return boolean
function Connection:_started()
  return self.session_id ~= nil and self._waiting == nil
end

---Apply the user's `defaults.session_config_options`
---@return boolean success, string|nil err
function Connection:_apply_options()
  local desired = self.resolved.defaults.session_config_options or {}
  for _, category in ipairs(options.categories(desired)) do
    local value = desired[category]
    if type(value) == "function" then
      value = value(self.resolved)
    end
    if type(value) == "string" and value ~= "" then
      local change, err = options.change({ category = category, config_options = self.options, value = value })
      if err then
        return false, err
      end
      if change then
        local ok
        ok, err = self:set_option({ config_id = change.id, value = change.value })
        if not ok then
          return false, err
        end
      end
    end
  end
  return true
end

---@param opts { config_id: string, value: string }
---@return boolean success, string|nil err
function Connection:set_option(opts)
  local config_id, value = opts.config_id, opts.value
  local result, err = self:request({
    method = METHODS.SESSION_SET_CONFIG_OPTION,
    params = { sessionId = self.session_id, configId = config_id, value = value },
    timeout = self:_timeout(),
  })
  if err then
    return false, ("the agent couldn't set %s to %s: %s"):format(config_id, value, err)
  end
  if not self:_keep_options(result) then
    for _, option in ipairs(self.options) do
      if option.id == config_id then
        option.currentValue = value
      end
    end
  end
  return true
end

---@return string[]
function Connection:models()
  local opt = options.find({ category = "model", config_options = self.options })
  return opt and options.values(opt) or {}
end

---@param opts { handlers: agentsdk.ACP.Prompt.Handlers, messages: table }
---@return agentsdk.ACP.Prompt
function Connection:prompt(opts)
  local handlers, messages = opts.handlers, opts.messages
  return Prompt.new({ connection = self, handlers = handlers, messages = messages })
end

function Connection:_wake()
  local idle = self._idle
  self._idle = {}
  for _, callback in ipairs(idle) do
    vim.schedule(callback)
  end
end

---@param prompt agentsdk.ACP.Prompt
function Connection:release(prompt)
  if self.active_prompt == prompt then
    self.active_prompt = nil
    self:_wake()
  end
end

---Wait for a cancelled turn to end, giving up on an agent that never answers it
function Connection:wait_idle()
  while self.active_prompt do
    local prompt = self.active_prompt
    local released = async.timeout({
      func = function()
        vim.async.await(function(callback)
          table.insert(self._idle, callback)
        end)
      end,
      ms = self:_timeout(),
    })
    if not released then
      self:release(prompt)
    end
  end
end

--=============================================================================
-- The SDK's side: turn the connection into the events a session handles
--=============================================================================

---Fields from the spec's ToolCall, with the agent's own extras under `meta`
---@param tool_call table
---@return table
local function to_tool_call(tool_call)
  -- Claude's agent marks a subagent's calls with the Task call that started it
  local claude = type(tool_call._meta) == "table" and tool_call._meta.claudeCode or nil
  local parent_id = type(claude) == "table" and claude.parentToolUseId or nil
  -- An agent can send `null` for no name, or to leave an earlier one unchanged
  local name, arguments = type(tool_call.name) == "string" and tool_call.name or nil, tool_call.rawInput
  if tools.is_own(tool_call) then
    name, arguments = tools.plain(tool_call)
  else
    local mcp_name, mcp_arguments = tools.mcp_call(tool_call)
    if mcp_name then
      name, arguments = mcp_name, mcp_arguments
    end
  end
  return {
    id = tool_call.toolCallId,
    title = tool_call.title,
    name = name,
    kind = tool_call.kind,
    status = tool_call.status,
    content = tool_call.content,
    locations = tool_call.locations,
    arguments = arguments,
    output = tool_call.rawOutput,
    meta = tool_call._meta,
    parent_id = type(parent_id) == "string" and parent_id or nil,
  }
end

---@param usage table
---@return table
local function to_usage(usage)
  -- An agent can send `null` for a count it doesn't have
  local function count(field)
    return type(usage[field]) == "number" and usage[field] or nil
  end
  local input, output, total = count("inputTokens"), count("outputTokens"), count("totalTokens")
  local cache_read, cache_write = count("cachedReadTokens"), count("cachedWriteTokens")

  -- `input_tokens` includes cached tokens. ACP's draft agrees, but some agents leave them out, which their total shows
  local cached = (cache_read or 0) + (cache_write or 0)
  if input and (cached > input or total == input + (output or 0) + cached) then
    input = input + cached
  end

  return {
    type = "usage",
    input_tokens = input,
    output_tokens = output,
    cache_read_input_tokens = cache_read,
    cache_creation_input_tokens = cache_write,
  }
end

---The handlers for what an agent sends in a reply, live or replayed
---@param emit fun(event: table)
---@return agentsdk.ACP.Prompt.Handlers
local function reply_handlers(emit)
  local function emit_tool_call(kind)
    return function(tool_call)
      emit(vim.tbl_extend("force", to_tool_call(tool_call), { type = kind }))
    end
  end
  return {
    text = function(text)
      emit({ type = "text", text = text })
    end,
    reasoning = function(text)
      emit({ type = "reasoning", text = text })
    end,
    tool_call = emit_tool_call("tool_call"),
    tool_update = emit_tool_call("tool_update"),
  }
end

---Turn a replayed conversation into events, with each prompt whole
---@param emit fun(event: table)
---@return { finish: fun(), on_update: fun(update: table) }
local function replay(emit)
  local chunks, message_id = {}, nil
  local function finish()
    if #chunks > 0 then
      local prompt = table.concat(chunks)
      chunks = {}
      emit({ type = "prompt", prompt = prompt })
    end
  end
  local handlers = reply_handlers(function(event)
    finish()
    emit(event)
  end)

  return {
    finish = finish,
    on_update = function(update)
      if update.sessionUpdate ~= "user_message_chunk" then
        return Prompt.route({ handlers = handlers, update = update })
      end
      if update.messageId ~= message_id then
        finish()
      end
      message_id = update.messageId
      local content = update.content
      if type(content) == "table" and content.type == "text" and content.text ~= "" then
        table.insert(chunks, content.text)
      end
    end,
  }
end

---List an agent's past sessions, in a process that ends once they're listed
---@async
---@param adapter agentsdk.ACPAdapter
---@return agentsdk.PastSession[]|nil sessions, string|nil err
function Connection.past_sessions(adapter)
  local connection = Connection.new({ adapter = adapter })
  -- Closing the task raises here, and the agent must still be stopped
  local ok, sessions, err = pcall(connection._list, connection)
  connection:close()
  if not ok then
    error(sessions, 0)
  end
  return sessions, err and "AgentSDK: " .. err
end

---Connect a session to an ACP agent
---@param opts agentsdk.ConnectOpts
---@return agentsdk.Connection
function Connection.connect(opts)
  local adapter = opts.adapter --[[@as agentsdk.ACPAdapter]]
  local agent = vim.deepcopy(adapter)
  agent.defaults = agent.defaults or {}
  -- The agent learns what the editor can do once, so the session's handlers decide it
  local file_requests = opts.file_requests or {}
  agent.initialize = agent.initialize or {}
  agent.initialize.clientCapabilities = agent.initialize.clientCapabilities or {}
  agent.initialize.clientCapabilities.fs = {
    readTextFile = file_requests.read_file == true,
    writeTextFile = file_requests.write_file == true,
  }
  local params = vim.tbl_extend("force", agent.parameters or {}, {
    mode = opts.mode,
    model = opts.model,
    thought_level = opts.thought_level,
  })
  agent.defaults.session_config_options = vim.tbl_extend(
    "force",
    agent.defaults.session_config_options or {},
    require("agentsdk.adapters.parameters").translate({ params = params, target = "acp" })
  )

  local connection = Connection.new({
    adapter = agent,
    mcp_servers = opts.mcp_servers,
    on_change = opts.emit,
    system_prompt = opts.system_prompt,
    tools = opts.tools,
  })
  local client = {}

  connection.on_options = function()
    adapter.capabilities.models = connection:models()
    if opts.on_options then
      opts.on_options()
    end
  end

  ---Start the agent, and report the models and tool support it has
  ---@async
  ---@return boolean ok, string|nil err
  function client:open()
    local ok, err = connection:open()
    if not ok then
      return false, "AgentSDK: " .. err
    end
    adapter.capabilities.tools = tools.supported(connection.agent_info)
    -- Outside this task, or one the plugin's handler starts would belong to it
    vim.async.await(function(callback)
      vim.schedule(function()
        connection.on_options()
        callback()
      end)
    end)
    return true
  end

  ---@return agentsdk.Option[]
  function client:options()
    return connection:_started() and options.list(connection.options) or {}
  end

  ---@async
  ---@param change { id: string, value: string }
  ---@return boolean ok, string|nil value_or_err The value the agent now has, or why it has no new one
  function client:set_option(change)
    if connection._exited then
      return false, "AgentSDK: " .. connection._exited
    end
    local id = change.id
    local needed, err = options.change_by_id({ config_options = connection.options, id = id, value = change.value })
    if err then
      return false, "AgentSDK: " .. err
    end
    if needed then
      local ok
      ok, err = connection:set_option({ config_id = needed.id, value = needed.value })
      if not ok then
        return false, "AgentSDK: " .. err
      end
      adapter.capabilities.models = connection:models()
    end
    local option = options.find_by_id({ config_options = connection.options, id = id })
    return true, option and option.currentValue or change.value
  end

  function client:request(request_opts)
    local emit, request = request_opts.emit, request_opts.request
    local state = { cancelled = false }

    vim.async.run(function()
      local ok, err = client:open()
      if state.cancelled then
        return
      end
      if not ok then
        return emit({ type = "error", message = err })
      end

      connection:wait_idle()
      if state.cancelled then
        return
      end

      state.prompt = connection:prompt({
        handlers = vim.tbl_extend("error", reply_handlers(emit), {
          permission = function(permission)
            emit({
              type = "permission_request",
              tool_call = to_tool_call(permission.tool_call or {}),
              options = vim.tbl_map(function(option)
                return { id = option.optionId, name = option.name, kind = option.kind }
              end, permission.options),
              respond = permission.respond,
            })
          end,
          run_tool = function(call)
            emit(vim.tbl_extend("force", call, { type = "tool_call" }))
          end,
          read_file = function(file)
            emit(vim.tbl_extend("force", file, { type = "read_file" }))
          end,
          write_file = function(file)
            emit(vim.tbl_extend("force", file, { type = "write_file" }))
          end,
          done = function(stop_reason, usage)
            if type(usage) == "table" then
              emit(to_usage(usage))
            end
            if stop_reason == "refusal" then
              return emit({ type = "error", message = "The agent declined this request" })
            elseif stop_reason == "cancelled" then
              return emit({ type = "error", message = "The agent stopped the reply", cancelled = true })
            end
            emit({ type = "done" })
          end,
          error = function(message)
            emit({ type = "error", message = message })
          end,
        }),
        messages = request.content,
      })
      state.prompt:send()
    end)

    return function()
      state.cancelled = true
      if state.prompt then
        state.prompt:cancel()
      end
    end
  end

  function client:resume(resume_opts)
    local emit = resume_opts.emit
    local conversation = replay(emit)
    connection._past = { id = resume_opts.id, on_update = conversation.on_update }

    vim.async.run(function()
      local ok, err = client:open()
      connection._past = nil
      if not ok then
        return emit({ type = "error", message = err })
      end
      conversation.finish()
      emit({ type = "done" })
    end)
  end

  function client:close()
    connection._closed = true
    connection:close()
  end

  return client
end

return Connection
