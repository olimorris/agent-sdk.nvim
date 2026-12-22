--=============================================================================
-- Servers - the MCP servers in the user's setup(), and their tools as a session offers them
--=============================================================================
local Client = require("agentsdk.mcp")
local log = require("agentsdk.log")
local tools = require("agentsdk.adapters.tools")

local M = {}

---@class agentsdk.Config.MCPServer: agentsdk.MCP.ServerConfig
---@field allowed_tools? string[] Tools that run without asking. The plugin's permission handler decides the rest

---@class agentsdk.MCP.Server
---@field allowed table<string, boolean>
---@field client agentsdk.MCP.Client

---@class agentsdk.MCP.Tool
---@field allowed boolean Whether the user lets it run without asking
---@field client agentsdk.MCP.Client
---@field name string The server's own name for the tool

---@class agentsdk.MCP.Loaded
---@field by_name table<string, agentsdk.MCP.Tool> Keyed by the name the model sees
---@field tools agentsdk.Tool[]

local configured = {}
-- One process per server, shared by every session that uses it
local running = {}

---Replace the user's servers, stopping any that are running
---@param servers? table<string, agentsdk.Config.MCPServer>
function M.configure(servers)
  for _, server in pairs(running) do
    server.client:close()
  end
  configured, running = servers or {}, {}
end

---@param name string
---@return agentsdk.MCP.Server|nil server, string|nil err
local function get(name)
  if running[name] then
    return running[name]
  end
  local config = configured[name]
  if config == nil then
    return nil,
      ('AgentSDK: no MCP server named "%s". Add it to require("agentsdk").setup({ mcp_servers = ... })'):format(
        tostring(name)
      )
  end
  if type(config) ~= "table" or type(config.command) ~= "table" or #config.command == 0 then
    return nil, ('AgentSDK: MCP server "%s" needs a command, e.g. { "uvx", "mcp-server-fetch" }'):format(name)
  end
  local allowed = config.allowed_tools or {}
  if type(allowed) ~= "table" then
    return nil, ('AgentSDK: MCP server "%s" needs allowed_tools to be a list'):format(name)
  end

  local server = { allowed = {}, client = Client.new({ config = config, name = name }) }
  for _, tool in ipairs(allowed) do
    server.allowed[tool] = true
  end
  running[name] = server
  return server
end

---Find the servers a user gave a plugin, without starting them
---@param names string[]
---@return table<string, agentsdk.MCP.Server>|nil servers, string|nil err
function M.find(names)
  local servers = {}
  for _, name in ipairs(names) do
    local server, err = get(name)
    if not server then
      return nil, err
    end
    servers[name] = server
  end
  return servers
end

---Name a tool as Claude Code does, in the characters every API accepts
---@param server string
---@param tool string
---@return string
local function public_name(server, tool)
  return (("mcp__%s__%s"):format(server, tool):gsub("[^%w_%-]", "_"):sub(1, 64))
end

---Start the servers and list their tools, leaving out any that fail
---@async
---@param servers table<string, agentsdk.MCP.Server>
---@return agentsdk.MCP.Loaded
function M.load(servers)
  local names = vim.tbl_keys(servers)
  -- The same order every time, so providers can cache the start of the request
  table.sort(names)
  local tasks = {}
  for index, name in ipairs(names) do
    tasks[index] = vim.async.run(function()
      return servers[name].client:tools()
    end)
  end

  local loaded = { by_name = {}, tools = {} }
  for index, name in ipairs(names) do
    local server = servers[name]
    local listed, err = vim.async.await(tasks[index])
    if not listed then
      log.warn("mcp tools left out", name, err)
    end
    for _, tool in ipairs(listed or {}) do
      local public = vim.tbl_extend("force", tool, { name = public_name(name, tool.name) })
      local ok, invalid = tools.validate({ public })
      if not ok or loaded.by_name[public.name] then
        log.warn("mcp tool left out", name, tool.name, invalid or "another tool has the same name")
      else
        table.insert(loaded.tools, public)
        loaded.by_name[public.name] =
          { allowed = server.allowed[tool.name] == true, client = server.client, name = tool.name }
      end
    end
  end
  return loaded
end

return M
