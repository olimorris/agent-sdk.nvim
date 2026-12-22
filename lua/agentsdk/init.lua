-- Checked before anything else loads, as the SDK is built on vim.async, which older versions don't have.
-- Level 0 drops the file and line, as the user reads this one
if vim.fn.has("nvim-0.13") == 0 then
  error(("AgentSDK needs Neovim 0.13 or later, but %s is installed. Update Neovim"):format(tostring(vim.version())), 0)
end

local adapters = require("agentsdk.adapters")

---@class agentsdk.SDK: agentsdk.Plugin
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
    vim.log.set_level(require("agentsdk.log"), level)
  end
  return true
end

---@class agentsdk.UseOpts
---@field plugin string The plugin's name, for error messages
---@field version? string The AgentSDK version the plugin was built for, like "0.1". Default "latest"

---Get the API for a plugin, or raise an error if it needs a newer AgentSDK
---@param opts agentsdk.UseOpts
---@return agentsdk.Plugin
function M.use(opts)
  if type(opts) ~= "table" or type(opts.plugin) ~= "string" then
    error('AgentSDK: use() needs your plugin\'s name, as in use({ plugin = "your_plugin", version = "0.1" })', 2)
  end

  local wanted = opts.version
  if wanted == nil or wanted == "latest" then
    return require("agentsdk.plugin")
  end

  local parsed = type(wanted) == "string" and wanted:match("^%d+%.%d+[%d.]*$") and vim.version.parse(wanted)
  if not parsed then
    error(('AgentSDK: %s asked for version %s. Use one like "0.1"'):format(opts.plugin, vim.inspect(wanted)), 2)
  end

  local version = require("agentsdk.version")
  if vim.version.gt(parsed, version.current) then
    -- Raised rather than returned, so a plugin can't carry on without an API it needs.
    -- Level 0 drops the file and line, as the user reads this one
    local message = "%s needs AgentSDK %s, but %s is installed. Update AgentSDK"
    error(message:format(opts.plugin, wanted, version.current), 0)
  end
  if vim.version.lt(parsed, version.oldest) then
    -- The plugin may never use what changed, so it gets the latest API rather than stopping
    local message = "%s was built for AgentSDK %s, which %s no longer supports. If something breaks, update %s"
    vim.notify_once(message:format(opts.plugin, wanted, version.current, opts.plugin), vim.log.levels.WARN)
  end
  return require("agentsdk.plugin")
end

-- A plugin that skips use() gets the latest API
return setmetatable(M, {
  __index = function(_, key)
    return require("agentsdk.plugin")[key]
  end,
})
