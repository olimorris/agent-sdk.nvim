local adapters = require("agentsdk.adapters")

local M = {}

---@class agentsdk.Config
---@field adapters? table<string, table|string>
---@field http? agentsdk.Config.HTTP Options for every HTTP adapter request, which ACP agents ignore
---@field log_level? vim.log.levels|"trace"|"debug"|"info"|"warn"|"error"|"off"
---@field mcp_servers? table<string, agentsdk.Config.MCPServer>

---@class agentsdk.Config.HTTP
---@field allow_insecure? boolean Skip TLS certificate checks. Becomes curl's --insecure. Default false
---@field proxy? string Proxy for requests, as [protocol://]host[:port], passed to curl's --proxy

---@param level any
---@return vim.log.levels|nil
local function to_level(level)
  if type(level) == "number" then
    return level
  end
  if type(level) == "string" then
    return vim.log.levels[level:upper()]
  end
end

---Configure the user's adapters, MCP servers, HTTP options and log level
---@param opts agentsdk.Config?
---@return boolean ok, string|nil err
function M.setup(opts)
  opts = opts or {}
  adapters.configure(opts.adapters)
  require("agentsdk.utils.curl").configure(opts.http)
  require("agentsdk.mcp.servers").configure(opts.mcp_servers)
  if opts.log_level ~= nil then
    local level = to_level(opts.log_level)
    if not level then
      return false,
        ("AgentSDK: log_level %s isn't one of trace, debug, info, warn, error or off"):format(
          vim.inspect(opts.log_level)
        )
    end
    vim.log.set_level(M.log, level)
  end
  return true
end

---Get an adapter by the name the user gave it in setup()
---@param name string
---@return agentsdk.Adapter?, string?
function M.adapter(name)
  return adapters.resolve(name)
end

---List the sessions an agent kept for the current directory
---@async
---@param adapter agentsdk.Adapter
---@return agentsdk.PastSession[]? sessions
---@return string? err
function M.past_sessions(adapter)
  if type(adapter) ~= "table" then
    error("AgentSDK: sdk.past_sessions() needs an adapter from sdk.adapter()", 2)
  end
  if type(adapter.past_sessions) ~= "function" then
    return nil, ("AgentSDK: the adapter %s doesn't keep past sessions"):format(tostring(adapter.name))
  end
  return adapter.past_sessions(adapter)
end

---Start a session with an adapter
---@param opts agentsdk.SessionOpts
---@return agentsdk.Session
function M.session(opts)
  return require("agentsdk.session").new(opts)
end

-- Loaded on first use, so requiring the SDK doesn't create the log directory
return setmetatable(M, {
  __index = function(_, key)
    if key == "log" then
      return require("agentsdk.log")
    end
    if key == "permissions" then
      return require("agentsdk.permissions")
    end
  end,
})
