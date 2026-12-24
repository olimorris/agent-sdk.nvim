--=============================================================================
-- MCP - run a user's MCP server over stdio, list its tools and call them
-- Ref: https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio
--=============================================================================
local adapter_utils = require("agentsdk.adapters.utils")
local async = require("agentsdk.utils.async")
local log = require("agentsdk.log")

-- From this version on, every request says who's asking and there's no handshake
local MODERN = "2026-07-28"
-- Versions that start with an `initialize` handshake, newest first
local LEGACY = { "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05" }

local CLIENT_INFO = {
  name = "agentsdk.nvim",
  version = require("agentsdk.version").current,
}

local UNSUPPORTED_VERSION = -32022

-- An older server may ignore a request it doesn't know, so the first one can't wait for long
local PROBE_TIMEOUT = 10000
local TIMEOUT = 30000
-- How long a server has to exit by itself once its stdin closes
local EXIT_TIMEOUT = 2000

---@class agentsdk.MCP.ServerConfig
---@field command string[]
---@field env? table<string, string|function> Extra environment variables, read as an adapter's `env` is
---@field timeout? number How long to wait for the server to start or list its tools, in milliseconds

---@class agentsdk.MCP.Result
---@field content string
---@field is_error boolean Whether the tool itself failed, with `content` saying why

---@class agentsdk.MCP.Client
---@field config agentsdk.MCP.ServerConfig
---@field name string
---@field _legacy boolean Whether the server needed a handshake
---@field _next_id number
---@field _opening table|nil The task that's starting the server
---@field _pending table<number, fun(result: table|nil, err: table|nil)>
---@field _process table|nil
---@field _ready boolean
---@field _stderr string The last thing the server wrote to stderr
---@field _stdout string
local Client = {}
Client.__index = Client

---Create a client for a server, which starts on first use
---@param opts { config: agentsdk.MCP.ServerConfig, name: string }
---@return agentsdk.MCP.Client
function Client.new(opts)
  return setmetatable({
    config = opts.config,
    name = opts.name,
    _legacy = false,
    _next_id = 1,
    _pending = {},
    _ready = false,
    _stderr = "",
    _stdout = "",
  }, Client)
end

---Add the server's name to an error, as a user can have several
---@param message string
---@return string
function Client:_error(message)
  return ("the MCP server %s %s"):format(self.name, message)
end

--=============================================================================
-- JSON-RPC over the server's stdio
--=============================================================================

---@param message table
---@return boolean
function Client:_write(message)
  if not self._process then
    return false
  end
  message.jsonrpc = "2.0"
  log.debug("mcp send", self.name, message)
  return (pcall(self._process.write, self._process, vim.json.encode(message) .. "\n"))
end

---@param params table
---@return table
function Client:_with_meta(params)
  if self._legacy then
    return next(params) and params or vim.empty_dict()
  end
  return vim.tbl_extend("force", params, {
    _meta = {
      ["io.modelcontextprotocol/clientCapabilities"] = vim.empty_dict(),
      ["io.modelcontextprotocol/clientInfo"] = CLIENT_INFO,
      ["io.modelcontextprotocol/protocolVersion"] = MODERN,
    },
  })
end

---Send a request and wait for its reply, cancelling it if the task is closed
---@async
---@param opts { method: string, params?: table, timeout?: number }
---@return table|nil result, table|nil err
function Client:_request(opts)
  local method = opts.method
  local function send()
    return vim.async.await(function(callback)
      local id = self._next_id
      self._next_id = id + 1
      self._pending[id] = callback
      if not self:_write({ id = id, method = method, params = self:_with_meta(opts.params or {}) }) then
        self._pending[id] = nil
        vim.schedule(function()
          callback(nil, { message = self:_error("isn't running") })
        end)
      end
      return {
        close = function(_, closed)
          self._pending[id] = nil
          -- A server can't be told to cancel until it's ready
          if self._ready then
            self:_write({ method = "notifications/cancelled", params = self:_with_meta({ requestId = id }) })
          end
          if closed then
            closed()
          end
        end,
      }
    end)
  end
  if not opts.timeout then
    return send()
  end

  local ok, result, err = async.timeout({ func = send, ms = opts.timeout })
  if not ok then
    return nil, { message = self:_error(("took too long to answer %s"):format(method)), timed_out = true }
  end
  return result, err
end

---@param line string
function Client:_on_line(line)
  -- Dropping nulls means a missing field and an empty one read the same
  local ok, message = pcall(vim.json.decode, line, { luanil = { object = true } })
  if not ok or type(message) ~= "table" then
    return log.warn("mcp unreadable line", self.name, line)
  end
  log.debug("mcp recv", self.name, message)

  if message.method then
    if message.id == nil then
      return
    end
    -- Only older servers ask the client for things, and an unanswered one could wait forever
    if message.method == "ping" then
      self:_write({ id = message.id, result = vim.empty_dict() })
    else
      self:_write({ id = message.id, error = { code = -32601, message = "Method not found: " .. message.method } })
    end
    return
  end

  local callback = message.id and self._pending[message.id]
  if callback then
    self._pending[message.id] = nil
    if message.error then
      local text = type(message.error.message) == "string" and message.error.message or "unknown error"
      callback(nil, { code = message.error.code, data = message.error.data, message = self:_error("said: " .. text) })
    else
      callback(type(message.result) == "table" and message.result or {}, nil)
    end
  end
end

---@param data string
function Client:_on_stdout(data)
  local lines = vim.split(self._stdout .. data, "\n", { plain = true })
  self._stdout = table.remove(lines)
  for _, line in ipairs(lines) do
    if vim.trim(line) ~= "" then
      self:_on_line(line)
    end
  end
end

--=============================================================================
-- The server's process
--=============================================================================

---Resolve a server's environment variables by the same rules as an adapter's
---@async
---@param config agentsdk.MCP.ServerConfig
---@return table<string, string>|nil env, string|nil err
function Client.resolve_env(config)
  local resolved, err = adapter_utils.get_env_vars({ adapter = { env = config.env } })
  if not resolved then
    return nil, err
  end
  local env = {}
  for key, value in pairs(resolved.env_replaced) do
    -- An unset variable resolves to its own name, which the server would read as a credential
    if value ~= key and value ~= "" then
      env[key] = value
    end
  end
  return env
end

---@async
---@return boolean success, string|nil err
function Client:_spawn()
  local env, err = Client.resolve_env(self.config)
  if not env then
    return false, err
  end
  -- Raises if `close` was called while an `env` function blocked, as that function has nothing to await
  vim.async.checkpoint()

  self._stdout, self._stderr = "", ""
  local process
  local ok, result = pcall(
    vim.system,
    self.config.command,
    {
      cwd = vim.fn.getcwd(),
      env = env,
      stdin = true,
      stderr = function(_, data)
        if data then
          self._stderr = data
          log.debug("mcp stderr", self.name, data)
        end
      end,
      stdout = vim.schedule_wrap(function(_, data)
        if data and process == self._process then
          self:_on_stdout(data)
        end
      end),
    },
    vim.schedule_wrap(function(exit)
      self:_on_exit({ code = exit.code, process = process })
    end)
  )
  if not ok then
    return false, self:_error(("couldn't start: %s"):format(result))
  end
  process = result
  self._process = process
  log.info("mcp server started", self.name)
  return true
end

---Forget the process and fail everything waiting on it
---@param message string
function Client:_reset(message)
  local pending = self._pending
  self._legacy, self._pending, self._process, self._ready = false, {}, nil, false
  for _, callback in pairs(pending) do
    callback(nil, { message = message })
  end
end

---@param opts { code: number, process: table }
function Client:_on_exit(opts)
  -- A closed server can exit after its replacement has started
  if opts.process ~= self._process then
    return
  end
  local last = vim.trim(self._stderr):match("([^\n]*)$")
  local message = self:_error(("exited with code %d"):format(opts.code))
  -- Only logged, as the message can reach a model and stderr can hold a credential
  log.warn(message, last)
  self:_reset(message)
end

--=============================================================================
-- Agreeing on a version
--=============================================================================

---@param versions any The versions the server says it supports
---@return string|nil
local function pick_legacy(versions)
  for _, version in ipairs(LEGACY) do
    if type(versions) == "table" and vim.tbl_contains(versions, version) then
      return version
    end
  end
end

---Start the session that servers before 2026-07-28 need
---@async
---@param version string
---@return boolean success, string|nil err
function Client:_initialize(version)
  self._legacy = true
  local result, err = self:_request({
    method = "initialize",
    params = { capabilities = vim.empty_dict(), clientInfo = CLIENT_INFO, protocolVersion = version },
    timeout = self.config.timeout or TIMEOUT,
  })
  if not result then
    return false, err.message
  end
  if not vim.tbl_contains(LEGACY, result.protocolVersion) then
    return false, self:_error(("uses MCP %s, which AgentSDK doesn't support"):format(tostring(result.protocolVersion)))
  end
  self:_write({ method = "notifications/initialized" })
  return true
end

---Agree on a version with the server, starting a session if it needs one
---@async
---@return boolean success, string|nil err
function Client:_negotiate()
  local result, err = self:_request({
    method = "server/discover",
    timeout = math.min(self.config.timeout or TIMEOUT, PROBE_TIMEOUT),
  })
  local versions
  if result then
    versions = result.supportedVersions or {}
  elseif err.code == UNSUPPORTED_VERSION then
    versions = type(err.data) == "table" and err.data.supported or {}
  elseif not self._process then
    return false, err.message
  else
    -- Older servers fail an unknown first request in different ways, or never answer it
    return self:_initialize(LEGACY[1])
  end

  if vim.tbl_contains(versions, MODERN) then
    return true
  end
  local legacy = pick_legacy(versions)
  if legacy then
    return self:_initialize(legacy)
  end
  return false, self:_error(("only supports MCP %s"):format(table.concat(versions, ", ")))
end

---Start the server if it isn't running, once however many callers are waiting
---@async
---@return boolean success, string|nil err
function Client:_open()
  if self._ready then
    return true
  end
  if not self._opening then
    self._opening = vim
      .async
      .run(function()
        local ok, success, err = pcall(function()
          local spawned, spawn_err = self:_spawn()
          if not spawned then
            return false, spawn_err
          end
          return self:_negotiate()
        end)
        if not ok then
          success, err = false, self:_error("couldn't start: " .. tostring(success))
        end
        -- Raises if `close` stopped this start, as a later call can have begun another by now
        vim.async.checkpoint()
        -- The server can exit between its last reply and this task resuming
        if success and not self._process then
          success, err = false, self:_error("stopped before it was ready")
        end
        self._opening = nil
        if success then
          self._ready = true
        else
          self:close()
        end
        return success, err
      end)
      -- Detached, so stopping one reply doesn't stop the server another is waiting for
      :detach()
  end
  local finished, success, err = vim.async.pawait(self._opening)
  if not finished then
    -- Only `close` ends the task early
    return false, self:_error("was stopped")
  end
  return success, err
end

--=============================================================================
-- What the SDK uses
--=============================================================================

---List every tool the server offers, in the SDK's own format
---@async
---@return agentsdk.Tool[]|nil tools, string|nil err
function Client:tools()
  local ok, open_err = self:_open()
  if not ok then
    return nil, open_err
  end

  local tools, cursor = {}, nil
  repeat
    local result, err = self:_request({
      method = "tools/list",
      params = { cursor = cursor },
      timeout = self.config.timeout or TIMEOUT,
    })
    if not result then
      return nil, err.message
    end
    for _, tool in ipairs(result.tools or {}) do
      table.insert(tools, {
        name = tool.name,
        -- Optional in MCP, but every API needs one
        description = tool.description or tool.title or tool.name,
        parameters = tool.inputSchema,
      })
    end
    local previous = cursor
    cursor = result.nextCursor
  until cursor == nil or cursor == previous

  return tools
end

---Join the parts of a tool's result that a model can read as text
---@param result table
---@return string
local function to_text(result)
  local text = {}
  for _, block in ipairs(result.content or {}) do
    local resource = type(block.resource) == "table" and block.resource or {}
    -- A link is all the model gets of a file the server doesn't include
    table.insert(text, block.text or resource.text or block.uri or ("[%s]"):format(block.type))
  end
  if #text == 0 and result.structuredContent ~= nil then
    return vim.json.encode(result.structuredContent)
  end
  return table.concat(text, "\n")
end

---Call a tool, which has no time limit as some take minutes
---@async
---@param opts { arguments?: table, name: string }
---@return agentsdk.MCP.Result|nil result, string|nil err
function Client:call(opts)
  local ok, open_err = self:_open()
  if not ok then
    return nil, open_err
  end

  local arguments = opts.arguments or {}
  local result, err = self:_request({
    method = "tools/call",
    -- An empty Lua table would be sent as a list
    params = { arguments = next(arguments) and arguments or vim.empty_dict(), name = opts.name },
  })
  if not result then
    return nil, err.message
  end
  if result.resultType == "input_required" then
    return nil, self:_error("asked for more input, which AgentSDK doesn't support")
  end
  return { content = to_text(result), is_error = result.isError == true }
end

---Stop the server, which starts again on the next call
function Client:close()
  local opening, process = self._opening, self._process
  self._opening = nil
  if process then
    self:_reset(self:_error("was stopped"))
    -- Closing stdin asks the server to exit, and only one that doesn't is killed
    pcall(process.write, process, nil)
    vim.defer_fn(function()
      if not process:is_closing() then
        -- Sends SIGTERM, then SIGKILL to a server that ignores it
        process:close()
      end
    end, EXIT_TIMEOUT)
  end
  if opening then
    opening:close()
  end
end

return Client
