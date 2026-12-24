--=============================================================================
-- MCP - run a user's MCP server over stdio, list its tools and call them
-- Ref: https://modelcontextprotocol.io/specification/2026-07-28/basic/transports/stdio
--=============================================================================
local adapter_utils = require("agentsdk.adapters.utils")
local json_rpc = require("agentsdk.utils.json_rpc")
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
---@field _opening table|nil The task that's starting the server
---@field _process agentsdk.JsonRpc.Process
---@field _ready boolean
local Client = {}
Client.__index = Client

---Create a client for a server, which starts on first use
---@param opts { config: agentsdk.MCP.ServerConfig, name: string }
---@return agentsdk.MCP.Client
function Client.new(opts)
  local self = setmetatable({
    config = opts.config,
    name = opts.name,
    _legacy = false,
    _ready = false,
  }, Client)
  self._process = json_rpc.new({
    -- Dropping nulls means a missing field and an empty one read the same
    decode = { luanil = { object = true } },
    exit_timeout = EXIT_TIMEOUT,
    log = {
      received = function(message)
        log.debug("mcp recv", self.name, message)
      end,
      sent = function(message)
        log.debug("mcp send", self.name, message)
      end,
      stderr = function(data)
        log.debug("mcp stderr", self.name, data)
      end,
      unreadable = function(line)
        log.warn("mcp unreadable line", self.name, line)
      end,
    },
    on_cancel = function(id)
      -- A server can't be told to cancel until it's ready
      if self._ready then
        self._process:write({ method = "notifications/cancelled", params = self:_with_meta({ requestId = id }) })
      end
    end,
    on_exit = function(exit)
      return self:_on_exit(exit)
    end,
    on_message = function(message)
      self:_on_message(message)
    end,
  })
  return self
end

---Add the server's name to an error, as a user can have several
---@param message string
---@return string
function Client:_error(message)
  return ("the MCP server %s %s"):format(self.name, message)
end

--=============================================================================
-- Messages to and from the server
--=============================================================================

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

---Say why a request to the server has no result
---@param opts { failure: agentsdk.JsonRpc.Failure, method: string }
---@return { code?: number, data?: any, message: string, timed_out?: boolean }
function Client:_describe_failure(opts)
  local failure, reply = opts.failure, opts.failure.reply
  if failure.reason == "error_reply" then
    local text = type(reply.message) == "string" and reply.message or "unknown error"
    return { code = reply.code, data = reply.data, message = self:_error("said: " .. text) }
  elseif failure.reason == "timeout" then
    return { message = self:_error(("took too long to answer %s"):format(opts.method)), timed_out = true }
  elseif failure.reason == "not_running" then
    return { message = self:_error("isn't running") }
  end
  return { message = failure.message }
end

---Send a request and wait for its reply, cancelling it if the task is closed
---@async
---@param opts { method: string, params?: table, timeout?: number }
---@return table|nil result, table|nil err
function Client:_request(opts)
  local result, failure = self._process:request({
    method = opts.method,
    params = self:_with_meta(opts.params or {}),
    timeout = opts.timeout,
  })
  if failure then
    return nil, self:_describe_failure({ failure = failure, method = opts.method })
  end
  return type(result) == "table" and result or {}
end

---Answer a request from the server, and ignore its notifications
---@param message table
function Client:_on_message(message)
  if message.id == nil then
    return
  end
  -- Only older servers ask the client for things, and an unanswered one could wait forever
  if message.method == "ping" then
    self._process:write({ id = message.id, result = vim.empty_dict() })
  else
    self._process:write({
      id = message.id,
      error = { code = -32601, message = "Method not found: " .. message.method },
    })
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

  local started, start_err = self._process:start({ command = self.config.command, env = env })
  if not started then
    return false, self:_error(("couldn't start: %s"):format(start_err))
  end
  log.info("mcp server started", self.name)
  return true
end

---Say that the server exited, and expect a new one to be different
---@param exit agentsdk.JsonRpc.Exit
---@return string message
function Client:_on_exit(exit)
  local message = self:_error(("exited with code %d"):format(exit.code))
  -- Only logged, as the message can reach a model and stderr can hold a credential
  log.warn(message, exit.last_stderr)
  self._legacy, self._ready = false, false
  return message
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
  self._process:write({ method = "notifications/initialized" })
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
  elseif not self._process:is_running() then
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
        if success and not self._process:is_running() then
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
  local opening = self._opening
  self._opening = nil
  self._legacy, self._ready = false, false
  self._process:stop(self:_error("was stopped"))
  if opening then
    opening:close()
  end
end

return Client
