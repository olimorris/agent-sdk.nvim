local adapters = require("agentsdk.adapters")

---The API a plugin gets from require("agentsdk"), or from use() for the version it names
---@class agentsdk.Plugin
---@field log vim.Log
---@field permissions table
local M = {}

---Get a copy of the user's adapter by name, or of one that needs no setup
---@param name string
---@return agentsdk.Adapter?, string?
function M.adapter(name)
  return adapters.resolve(name)
end

---List the adapters the user can pick, theirs first and then the SDK's own
---@return agentsdk.AdapterEntry[]
function M.adapters()
  return adapters.list()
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
