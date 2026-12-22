--=============================================================================
-- Tools - serve a plugin's tools to an agent as an MCP server, over ACP
-- Ref: https://agentclientprotocol.com/rfds/mcp-over-acp
--=============================================================================
local translate = require("agentsdk.adapters.tools").translate

local M = {}

-- The agent shows this name to the model, and it can't clash with a server the user configured
M.SERVER = "agentsdk"

local MCP_VERSION = "2026-07-28"

-- Claude Code drops a call that hasn't responded within a minute, or that then goes quiet for five
M.PROGRESS_MS = 30000

---@param agent_info table The agent's `initialize` result
---@return boolean
function M.supported(agent_info)
  local capabilities = agent_info.agentCapabilities
  local mcp = type(capabilities) == "table" and capabilities.mcpCapabilities
  return type(mcp) == "table" and mcp.acp == true
end

---Build the entry for the plugin's tools in `session/new`'s `mcpServers`
---@return table
function M.server()
  return { type = "acp", name = M.SERVER, serverId = M.SERVER }
end

---Check whether a tool call the agent reported is for one of the plugin's tools
---@param tool_call table
---@return boolean
function M.is_own(tool_call)
  -- Claude Code names the tool
  if type(tool_call.name) == "string" then
    return vim.startswith(tool_call.name, ("mcp__%s__"):format(M.SERVER))
  end
  -- Codex sends no name. The marker matters, as another tool's arguments could hold a `server` too
  local meta, input = tool_call._meta, tool_call.rawInput
  return type(meta) == "table" and meta.is_mcp_tool_call == true and type(input) == "table" and input.server == M.SERVER
end

---Replace the characters that agents and APIs don't accept in a name
---@param name string
---@return string
function M.safe_name(name)
  return (name:gsub("[^%w_%-]", "_"))
end

---Name an MCP server's tool as Claude Code does
---@param opts { server: string, tool: string }
---@return string
function M.mcp_name(opts)
  return M.safe_name(("mcp__%s__%s"):format(opts.server, opts.tool))
end

---Read a call to an MCP server's tool, or return nil for any other tool
---@param tool_call table
---@return string|nil name, table|nil arguments
function M.mcp_call(tool_call)
  local input = tool_call.rawInput
  if type(tool_call.name) == "string" then
    if vim.startswith(tool_call.name, "mcp__") then
      return M.safe_name(tool_call.name), input
    end
    return nil
  end
  -- Codex sends no name, and wraps the arguments
  local meta = tool_call._meta
  if
    type(meta) == "table"
    and meta.is_mcp_tool_call == true
    and type(input) == "table"
    and input.server
    and input.tool
  then
    return M.mcp_name({ server = input.server, tool = input.tool }), input.arguments
  end
end

---Name a replayed call to one of the plugin's tools as the plugin does
---@param tool_call table
---@return string name, table|nil arguments
function M.plain(tool_call)
  local input = tool_call.rawInput
  if type(tool_call.name) == "string" then
    return tool_call.name:sub(#("mcp__%s__"):format(M.SERVER) + 1), input
  end
  return input.tool, input.arguments
end

---Answer an MCP request other than `tools/call`
---@param opts { method: string, tools: agentsdk.Tool[] }
---@return table outcome
function M.answer(opts)
  -- The tools never change during a session, but another session's can differ, so nothing is cached
  local result = { resultType = "complete", ttlMs = 0, cacheScope = "private" }
  if opts.method == "server/discover" then
    result.supportedVersions = { MCP_VERSION }
    result.capabilities = { tools = vim.empty_dict() }
  elseif opts.method == "tools/list" then
    result.tools = translate({ format = "mcp", tools = opts.tools })
  else
    return { error = { code = -32601, message = "Method not found: " .. opts.method } }
  end
  return { result = result }
end

---Report progress until a tool call is answered, so the agent keeps waiting
---@param opts { notify: fun(message: table), params: table }
---@return fun() stop
function M.keep_alive(opts)
  local meta = opts.params.params._meta
  local token = type(meta) == "table" and meta.progressToken
  if token == nil or token == false or token == vim.NIL then
    return function() end
  end

  local progress = 0
  local timer = assert(vim.uv.new_timer())
  local function report()
    progress = progress + 1
    opts.notify({
      serverId = opts.params.serverId,
      requestId = opts.params.requestId,
      method = "notifications/progress",
      params = { progressToken = token, progress = progress },
    })
  end
  report()
  -- A timer still runs while `vim.fn.confirm()` blocks Neovim
  timer:start(M.PROGRESS_MS, M.PROGRESS_MS, report)

  return function()
    if not timer:is_closing() then
      timer:close()
    end
  end
end

---Build the outcome of a `tools/call`
---@param opts { content: any, is_error: boolean }
---@return table outcome
function M.outcome(opts)
  local content = opts.content
  if type(content) == "table" then
    content = vim.json.encode(content)
  end
  return {
    result = {
      resultType = "complete",
      content = { { type = "text", text = tostring(content == nil and "" or content) } },
      isError = opts.is_error,
    },
  }
end

return M
