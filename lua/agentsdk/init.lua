local adapters = require("agentsdk.adapters")

local M = {}

---@class agentsdk.Config
---@field adapters? table<string, table|string>
---@field http? agentsdk.Config.HTTP Options for every HTTP adapter request. ACP agents make their own requests and ignore them
---@field log_level? vim.log.levels|"trace"|"debug"|"info"|"warn"|"error"|"off"

---@class agentsdk.Config.HTTP
---@field proxy? string Send requests through this proxy, as [protocol://]host[:port]. Becomes curl's --proxy. Default nil
---@field allow_insecure? boolean Skip TLS certificate checks. Becomes curl's --insecure. Default false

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

---@param opts agentsdk.Config?
---@return boolean ok, string|nil err
function M.setup(opts)
  opts = opts or {}
  adapters.configure(opts.adapters)
  require("agentsdk.utils.curl").configure(opts.http)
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

---@param name string
---@return agentsdk.Adapter?, string?
function M.adapter(name)
  return adapters.resolve(name)
end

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
