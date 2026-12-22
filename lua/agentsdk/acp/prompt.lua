--=============================================================================
-- Prompt - Adapted from CodeCompanion's codecompanion/acp/prompt_builder.lua
--=============================================================================
local METHODS = require("agentsdk.acp.methods")
local acp_adapter = require("agentsdk.adapters.acp")
local tools = require("agentsdk.acp.tools")

---@class agentsdk.ACP.PermissionRequest
---@field options table[]
---@field respond fun(option_id: string|nil)
---@field tool_call table

---@class agentsdk.ACP.ReadFileRequest
---@field fail fun(err: string)
---@field limit number|nil
---@field line number|nil
---@field path string
---@field respond fun(text: string)

---@class agentsdk.ACP.RunToolRequest
---@field arguments table
---@field fail fun(message: string)
---@field id string
---@field name string
---@field respond fun(content: any)

---@class agentsdk.ACP.WriteFileRequest
---@field content string
---@field fail fun(err: string)
---@field path string
---@field respond fun()

---@class agentsdk.ACP.Prompt.Handlers
---@field done? fun(stop_reason: string, usage: table|nil)
---@field error? fun(message: string)
---@field permission? fun(request: agentsdk.ACP.PermissionRequest)
---@field read_file? fun(request: agentsdk.ACP.ReadFileRequest)
---@field reasoning? fun(text: string)
---@field run_tool? fun(request: agentsdk.ACP.RunToolRequest)
---@field text? fun(text: string)
---@field tool_call? fun(tool_call: table)
---@field tool_update? fun(tool_call: table)
---@field write_file? fun(request: agentsdk.ACP.WriteFileRequest)

---@class agentsdk.ACP.Prompt
---@field connection agentsdk.ACP.Connection
---@field handlers agentsdk.ACP.Prompt.Handlers
---@field messages table
---@field _finished boolean
---@field _mcp_calls table<string, table> What the agent has said about each call to an MCP tool, by id
---@field _own_calls table<string, boolean> The ids of the agent's calls to the plugin's own tools
---@field _permissions table<number, fun(option_id: string|nil)> Permission requests still waiting on an answer
---@field _requests table<number, fun(err: string)> File requests and tool calls still waiting on an answer
local Prompt = {}
Prompt.__index = Prompt

---@param opts { connection: agentsdk.ACP.Connection, handlers: agentsdk.ACP.Prompt.Handlers, messages: table }
---@return agentsdk.ACP.Prompt
function Prompt.new(opts)
  local connection, handlers, messages = opts.connection, opts.handlers, opts.messages
  local built = acp_adapter.call_handler({
    adapter = connection.resolved,
    args = {
      messages = messages,
      capabilities = connection.agent_info and connection.agent_info.agentCapabilities,
    },
    name = "build_messages",
  })

  return setmetatable({
    connection = connection,
    handlers = handlers,
    messages = built or messages,
    _mcp_calls = {},
    _finished = false,
    _permissions = {},
    _own_calls = {},
    _requests = {},
  }, Prompt)
end

function Prompt:send()
  self.connection.active_prompt = self
  self.connection:send({
    callback = function(result, err)
      self.connection:release(self)
      if err then
        return self:fail(err)
      end
      if type(result) ~= "table" or type(result.stopReason) ~= "string" then
        return self:fail("the agent ended its turn without a stop reason")
      end
      self:complete({ stop_reason = result.stopReason, usage = result.usage })
    end,
    method = METHODS.SESSION_PROMPT,
    params = {
      sessionId = self.connection.session_id,
      prompt = self.messages,
    },
  })
end

---Mark the prompt finished, so a late response or a second cancel does nothing
---@return boolean first
function Prompt:_finish()
  if self._finished then
    return false
  end
  self._finished = true
  return true
end

---@param handler? function
---@param ... any
local function call(handler, ...)
  if handler then
    handler(...)
  end
end

---Check whether the agent is calling one of the plugin's own tools
---@param tool_call table
---@return boolean
function Prompt:_is_own_call(tool_call)
  local id = tool_call.toolCallId
  -- Later messages about a call can leave out what identified it
  if id and not self._own_calls[id] and self.connection.serves_tools and tools.is_own(tool_call) then
    self._own_calls[id] = true
  end
  return self._own_calls[id] == true
end

---Fill in what a permission request leaves out about an MCP tool
---@param tool_call table
---@return table
function Prompt:_complete_mcp_call(tool_call)
  -- Codex sends only the id, so the user couldn't tell what they're allowing
  return vim.tbl_extend("keep", tool_call, self._mcp_calls[tool_call.toolCallId] or {})
end

---Pass a `session/update` to the handler for its kind
---@param opts { handlers: agentsdk.ACP.Prompt.Handlers, update: table }
function Prompt.route(opts)
  local handlers, update = opts.handlers, opts.update
  local kind = update.sessionUpdate
  local content = update.content
  local text = type(content) == "table" and content.type == "text" and content.text or nil

  if kind == "agent_message_chunk" and text and text ~= "" then
    call(handlers.text, text)
  elseif kind == "agent_thought_chunk" and text and text ~= "" then
    call(handlers.reasoning, text)
  elseif kind == "tool_call" then
    call(handlers.tool_call, update)
  elseif kind == "tool_call_update" then
    call(handlers.tool_update, update)
  end
end

---@param update table
function Prompt:on_update(update)
  -- The plugin hears about its own tools when the agent asks it to run one, as it does over HTTP
  if update.toolCallId and tools.mcp_call(update) then
    self._mcp_calls[update.toolCallId] = update
  end
  if not self._finished and not self:_is_own_call(update) then
    Prompt.route({ handlers = self.handlers, update = update })
  end
end

---@param opts { id: number, params: table }
function Prompt:on_permission(opts)
  local id, params = opts.id, opts.params
  local answered = false
  local function respond(option_id)
    if answered then
      return
    end
    answered = true
    self._permissions[id] = nil
    local outcome = option_id and { outcome = "selected", optionId = option_id } or { outcome = "cancelled" }
    self.connection:respond({ id = id, result = { outcome = outcome } })
  end
  self._permissions[id] = respond

  if self._finished then
    return respond(nil)
  end
  local tool_call = self:_complete_mcp_call(params.toolCall or {})
  local allowed = self.connection.allowed_tools[tools.mcp_call(tool_call) or ""] == true
  -- The plugin runs its own tools, so its handler decides, as it does over HTTP
  if allowed or self:_is_own_call(tool_call) then
    for _, option in ipairs(params.options or {}) do
      if option.kind == "allow_once" then
        return respond(option.optionId)
      end
    end
  end
  if not self.handlers.permission then
    return respond(nil)
  end
  self.handlers.permission({ tool_call = tool_call, options = params.options or {}, respond = respond })
end

Prompt.UNANSWERED = "The prompt ended before the editor answered"

---@param opts { handler: "read_file"|"write_file", id: number, params: table }
function Prompt:on_file(opts)
  local handler, id, params = opts.handler, opts.id, opts.params
  local answered = false
  local function answer(err, result)
    if answered then
      return
    end
    answered = true
    self._requests[id] = nil
    if err then
      self.connection:write({ id = id, error = { code = -32603, message = tostring(err) } })
    else
      self.connection:respond({ id = id, result = result })
    end
  end
  local function fail(err)
    answer(err == nil and "The editor couldn't complete the request" or err)
  end
  self._requests[id] = fail

  if self._finished or not self.handlers[handler] then
    return fail(Prompt.UNANSWERED)
  end
  if handler == "read_file" then
    self.handlers.read_file({
      path = params.path,
      line = params.line,
      limit = params.limit,
      respond = function(text)
        answer(nil, { content = text })
      end,
      fail = fail,
    })
  else
    self.handlers.write_file({
      path = params.path,
      content = params.content,
      respond = function()
        answer(nil, vim.empty_dict())
      end,
      fail = fail,
    })
  end
end

---@param opts { id: number, params: table }
function Prompt:on_tool(opts)
  local id, params = opts.id, opts.params
  local answered = false
  local stop = tools.keep_alive({
    notify = function(message)
      self.connection:notify({ method = METHODS.MCP_MESSAGE, params = message })
    end,
    params = params,
  })
  local function answer(content, is_error)
    if answered then
      return
    end
    answered = true
    self._requests[id] = nil
    stop()
    self.connection:respond({ id = id, result = tools.outcome({ content = content, is_error = is_error }) })
  end
  local function fail(message)
    answer(message, true)
  end
  self._requests[id] = fail

  if self._finished or not self.handlers.run_tool then
    return fail(Prompt.UNANSWERED)
  end
  local call = params.params
  self.handlers.run_tool({
    id = params.toolCallId or params.requestId,
    name = call.name,
    arguments = call.arguments or {},
    respond = function(content)
      answer(content, false)
    end,
    fail = fail,
  })
end

---Answer every request the plugin hasn't, so the agent isn't left waiting
function Prompt:_answer_requests()
  -- Ref: https://agentclientprotocol.com/protocol/prompt-turn#cancellation
  for _, respond in pairs(self._permissions) do
    respond(nil)
  end
  for _, fail in pairs(self._requests) do
    fail(Prompt.UNANSWERED)
  end
end

---@param message string
function Prompt:fail(message)
  if self:_finish() then
    self:_answer_requests()
    call(self.handlers.error, message)
  end
end

---@param opts { stop_reason: string, usage?: table }
function Prompt:complete(opts)
  local stop_reason, usage = opts.stop_reason, opts.usage
  if self:_finish() then
    self:_answer_requests()
    call(self.handlers.done, stop_reason, usage)
  end
end

---Stop the prompt and answer everything the agent is still waiting on
function Prompt:cancel()
  -- The turn stays active until the agent answers `session/prompt`, so its late updates are dropped
  -- rather than reaching the next prompt
  if not self:_finish() then
    return
  end
  if self.connection.session_id then
    self.connection:notify({ method = METHODS.SESSION_CANCEL, params = { sessionId = self.connection.session_id } })
  end
  self:_answer_requests()
end

return Prompt
