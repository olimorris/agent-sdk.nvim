local log = require("agentsdk.log")

local M = {}

---@class agentsdk.Request
---@field content table[]
---@field messages table[]?
---@field mode string?
---@field model string?
---@field stream boolean
---@field system_prompt string?
---@field thought_level string?
---@field tools agentsdk.Tool[]?

---@class agentsdk.RequestOpts
---@field emit fun(event: table) Called with each event of the reply
---@field request agentsdk.Request

---@class agentsdk.ConnectOpts
---@field adapter agentsdk.Adapter
---@field file_requests { read_file: boolean, write_file: boolean }? The file requests the plugin answers
---@field mode string?
---@field model string?
---@field system_prompt string?
---@field thought_level string?
---@field tools agentsdk.Tool[]?

---@class agentsdk.Connection
---@field close fun(self: agentsdk.Connection)
---@field request fun(self: agentsdk.Connection, opts: agentsdk.RequestOpts): fun()?

---@class agentsdk.RequestHandlers
---@field permission fun(data: table)?
---@field read_file fun(data: table)?
---@field tool_call fun(data: table)?
---@field write_file fun(data: table)?

---@class agentsdk.Handlers
---@field done fun(data: agentsdk.Reply)?
---@field error fun(data: table)?
---@field reasoning fun(data: table)?
---@field request agentsdk.RequestHandlers?
---@field text fun(data: table)?
---@field tool_update fun(data: table)?
---@field usage fun(data: table)?

---@class agentsdk.SessionOpts
---@field adapter agentsdk.Adapter
---@field mode string?
---@field model string?
---@field on agentsdk.Handlers?
---@field system_prompt string?
---@field thought_level string?
---@field tools agentsdk.Tool[]? The tools the model can call. An ACP agent that can't call them ignores them

---@class agentsdk.PromptOpts
---@field content string|table[] The prompt, as text or a list of content blocks
---@field on agentsdk.Handlers?
---@field stream boolean?

---@class agentsdk.Reply
---@field reasoning string?
---@field text string
---@field tool_calls table[]
---@field usage table?

---@class agentsdk.Session
---@field adapter agentsdk.Adapter
---@field closed boolean
---@field id integer
---@field messages table[]
---@field mode string?
---@field model string?
---@field on agentsdk.Handlers
---@field system_prompt string?
---@field thought_level string?
---@field tools agentsdk.Tool[]?
local Session = {}
Session.__index = Session

local live = {}
local last_id = 0
local autocmd_created = false

local function close_all_on_exit()
  if autocmd_created then
    return
  end
  autocmd_created = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("agentsdk", { clear = true }),
    callback = function()
      for _, session in ipairs(vim.tbl_keys(live)) do
        session:close()
      end
    end,
  })
end

-- What a plugin sends to retry a prompt whose finished tool calls are already in the history
local CONTINUE = "The last reply was cut off. Continue from where it stopped, without repeating finished tool calls."

local UNANSWERED = "The prompt ended before this tool call was answered, so it may not have finished"

local function stopped_event()
  return { type = "error", message = "The reply was stopped", cancelled = true }
end

-- What a model or agent is told, as the Lua error can hold paths and other details from the user's machine
local HANDLER_FAILED = "The plugin failed while handling this request"

---@return boolean ok
local function call(arg, handler)
  local ok, err = pcall(handler, arg)
  if not ok then
    vim.schedule(function()
      error(err, 0)
    end)
  end
  return ok
end

-- Autocmd data is plain data, so a listener can observe a request but never answer it
local function plain(value)
  if type(value) == "function" then
    return nil
  end
  if type(value) ~= "table" or value == vim.NIL or getmetatable(value) ~= nil then
    return value
  end
  local copy = {}
  for key, item in pairs(value) do
    copy[key] = plain(item)
  end
  return copy
end

---Fire `User AgentSDK<name>` so any config or plugin can watch the session
local function fire(fields, name, session)
  local data = plain(fields)
  data.session = session.id
  data.adapter = { name = session.adapter.name, type = session.adapter.type, model = session.model }
  local ok, err =
    pcall(vim.api.nvim_exec_autocmds, "User", { pattern = "AgentSDK" .. name, modeline = false, data = data })
  if not ok then
    vim.schedule(function()
      error(err, 0)
    end)
  end
end

local function normalise(content)
  if type(content) == "string" then
    return { { type = "text", text = content } }
  end
  return content
end

local function new_round()
  return { text = {}, reasoning = {}, tool_calls = {}, results = {}, owed = 0, answered = 0 }
end

---@param opts agentsdk.PromptOpts
---@param session agentsdk.Session
---@return table
local function new_turn(opts, session)
  local turn = {
    prompt = opts.content,
    on = opts.on or {},
    stream = opts.stream ~= false,
    finished = false,
    stopping = false,
    held = {},
    text = {},
    reasoning = {},
    tool_calls = {},
    round = new_round(),
    messages = { { role = "user", content = opts.content } },
  }
  turn.request = {
    content = normalise(opts.content),
    mode = session.mode,
    model = session.model,
    stream = turn.stream,
    system_prompt = session.system_prompt,
    thought_level = session.thought_level,
    tools = session.tools,
  }
  if session.adapter.type == "http" then
    turn.request.messages = vim.deepcopy(session.messages)
    vim.list_extend(turn.request.messages, vim.deepcopy(turn.messages))
  end
  return turn
end

local function build_reply(turn)
  return {
    text = table.concat(turn.text),
    reasoning = #turn.reasoning > 0 and table.concat(turn.reasoning) or nil,
    usage = turn.usage,
    tool_calls = turn.tool_calls,
  }
end

local requests =
  { tool_call = "tool_call", permission_request = "permission", read_file = "read_file", write_file = "write_file" }

local function handler_for(kind, session, turn)
  local request = requests[kind]
  if request then
    return (turn.on.request or {})[request] or (session.on.request or {})[request]
  end
  return turn.on[kind] or session.on[kind]
end

local function deliver(event, session, turn)
  if event.type == "tool_call" then
    local fields = vim.tbl_extend("force", {}, event)
    fields.type = nil
    fire(fields, "ToolCall", session)
  end
  local handler = handler_for(event.type, session, turn)
  local ok = handler and call(event, handler)
  if not ok and event.type == "tool_call" and event.needs_result then
    event.fail(handler and HANDLER_FAILED or "The plugin has no handler for tool calls")
  end
end

local function flush(session, turn)
  local held = turn.held
  turn.held = {}
  for _, event in ipairs(held) do
    deliver(event, session, turn)
  end
end

---@param round table
---@param reasoning table? The adapter's own form of the reasoning, which replaces the plain text
---@return table
local function assistant_message(round, reasoning)
  local assistant = { role = "llm", content = table.concat(round.text) }
  if #round.reasoning > 0 then
    assistant.reasoning = { content = table.concat(round.reasoning) }
  end
  if reasoning then
    assistant.reasoning = reasoning
  end
  if #round.tool_calls > 0 then
    assistant.tools = {
      calls = {},
    }
    for index, tool_call in ipairs(round.tool_calls) do
      assistant.tools.calls[index] = {
        id = tool_call.id,
        type = "function",
        ["function"] = {
          name = tool_call.name,
          arguments = vim.json.encode(tool_call.arguments or vim.empty_dict()),
        },
        _data = round.data and round.data[index] or nil,
      }
    end
  end
  return assistant
end

---Cut a failed prompt's messages back to its finished tool calls
---@return boolean kept false when no tool call finished, so nothing belongs in the history
local function keep_finished_tools(session, turn)
  -- Finished tool calls may have changed the user's files, so the history must still show them
  local round = turn.round
  if session.adapter.type ~= "http" then
    for _, tool_call in ipairs(turn.tool_calls) do
      if tool_call.status == "completed" or tool_call.status == "failed" then
        turn.messages[#turn.messages + 1] = assistant_message(round)
        return true
      end
    end
    return false
  end

  if round.ended and round.answered == 0 then
    turn.messages[#turn.messages] = nil
  elseif round.ended then
    -- Providers reject a call with no result, so one the plugin never answered gets an error
    for index, tool_call in ipairs(round.tool_calls) do
      turn.messages[#turn.messages + 1] = round.results[index]
        or { role = "tool", content = UNANSWERED, tools = { call_id = tool_call.id, is_error = true } }
    end
  end
  return #turn.messages > 1
end

---End the prompt with its reply, or with an error when there is none
---@param session agentsdk.Session
---@param turn table
---@param err? table
---@param reply? agentsdk.Reply
local function finish(session, turn, err, reply)
  turn.finished = true
  if session.turn == turn then
    session.turn = nil
  end

  if reply then
    vim.list_extend(session.messages, turn.messages)
    flush(session, turn)
    local handler = handler_for("done", session, turn)
    if handler then
      call(reply, handler)
    end
    fire({ reply = reply }, "Done", session)
  else
    local kept = keep_finished_tools(session, turn)
    if kept then
      vim.list_extend(session.messages, turn.messages)
    end
    err = vim.tbl_extend("force", err, { prompt = turn.prompt, retry = kept and CONTINUE or turn.prompt })
    deliver(err, session, turn)
    local fields = vim.tbl_extend("force", {}, err)
    fields.type = nil
    fire(fields, "Error", session)
  end

  turn.result = { reply, err, n = 2 }
  if turn.waiter then
    turn.waiter(reply, err)
  end
end

local enqueue

local function emit(event, session, turn)
  if turn.finished or turn.stopping then
    return
  end
  if event.type == "error" then
    log.error(session.adapter.name, event.message)
  end
  enqueue(event, session, turn)
end

local function send(session, turn)
  local connection = session.connection
  local ok, cancel = pcall(connection.request, connection, {
    emit = function(event)
      emit(event, session, turn)
    end,
    request = turn.request,
  })
  if not ok then
    return emit({ type = "error", message = tostring(cancel) }, session, turn)
  end
  if type(cancel) == "function" and not turn.finished then
    turn.cancel = cancel
  end
end

local function send_tool_results(session, turn)
  local round = turn.round
  if round.sent or not round.ended or round.answered < round.owed or turn.finished or turn.stopping then
    return
  end
  round.sent = true

  local results = {}
  for index in ipairs(round.tool_calls) do
    local message = round.results[index]
    turn.messages[#turn.messages + 1] = message
    results[#results + 1] = {
      type = "tool_result",
      tool_call_id = message.tools.call_id,
      content = message.content,
      is_error = message.tools.is_error,
    }
  end

  turn.round = new_round()
  turn.request = {
    content = results,
    messages = vim.list_extend(vim.deepcopy(session.messages), vim.deepcopy(turn.messages)),
    mode = session.mode,
    model = session.model,
    stream = turn.stream,
    system_prompt = session.system_prompt,
    thought_level = session.thought_level,
    tools = session.tools,
  }
  send(session, turn)
end

local function end_round(raw, session, turn)
  local round = turn.round
  round.ended = true
  turn.cancel = nil

  for field, value in pairs(round.usage or {}) do
    turn.usage = turn.usage or {}
    turn.usage[field] = type(value) == "number" and (turn.usage[field] or 0) + value or value
  end

  turn.messages[#turn.messages + 1] = assistant_message(round, raw.reasoning)

  if round.owed == 0 then
    return finish(session, turn, nil, build_reply(turn))
  end
  flush(session, turn)
  send_tool_results(session, turn)
end

local function update_tool_call(turn, update)
  for _, tool_call in ipairs(turn.tool_calls) do
    if tool_call.id == update.id then
      for field, value in pairs(update) do
        if field ~= "type" then
          tool_call[field] = value
        end
      end
    end
  end
end

local function tool_call_event(raw, session, turn)
  -- The adapter's opaque `_data` goes back in the history's call, and never to the plugin
  local data = raw._data
  raw = vim.tbl_extend("force", {}, raw)
  raw._data = nil
  -- An agent's call to one of the plugin's tools carries its own way to answer
  local respond, fail = raw.respond, raw.fail
  raw.respond, raw.fail = nil, nil
  local tool_call = vim.tbl_extend("force", {}, raw)
  tool_call.type = nil
  local round = turn.round
  local index = #round.tool_calls + 1
  round.tool_calls[index] = tool_call
  round.data = round.data or {}
  round.data[index] = data
  turn.tool_calls[#turn.tool_calls + 1] = vim.deepcopy(tool_call)

  local http = session.adapter.type == "http"
  if not http and not respond then
    local function ignore() end
    return vim.tbl_extend("force", raw, { needs_result = false, respond = ignore, fail = ignore })
  end

  if http then
    round.owed = round.owed + 1
  end
  local answered = false
  local function answer(content, is_error)
    if answered or turn.finished or turn.stopping then
      return
    end
    answered = true
    if http then
      round.results[index] = { role = "tool", content = content, tools = { call_id = raw.id, is_error = is_error } }
      round.answered = round.answered + 1
    end
    local update =
      { type = "tool_update", id = raw.id, status = is_error and "failed" or "completed", output = content }
    update_tool_call(turn, update)
    deliver(update, session, turn)
    if http then
      send_tool_results(session, turn)
    elseif is_error then
      fail(content)
    else
      respond(content)
    end
  end

  return vim.tbl_extend("force", raw, {
    needs_result = true,
    respond = function(content)
      answer(content)
    end,
    fail = function(message)
      answer(message, true)
    end,
  })
end

local function reject(options, respond)
  for _, kind in ipairs({ "reject_once", "reject_always" }) do
    for _, option in ipairs(options or {}) do
      if option.kind == kind then
        return respond(option.id)
      end
    end
  end
  respond(nil)
end

local function request_permission(raw, session, turn)
  local transport_respond = raw.respond
  local responded = false
  local function respond(option_id)
    if responded or turn.finished then
      return
    end
    responded = true
    transport_respond(option_id)
  end

  local handler = handler_for("permission_request", session, turn)
  if not handler then
    return reject(raw.options, respond)
  end
  if not call(vim.tbl_extend("force", raw, { respond = respond }), handler) then
    reject(raw.options, respond)
  end
end

-- Only ACP agents send these, and only when the session has the handler, as that's what the agent was told
local function request_file(raw, session, turn)
  local answered = false
  local function guard(answer)
    return function(...)
      if answered or turn.finished or turn.stopping then
        return
      end
      answered = true
      answer(...)
    end
  end
  local data = vim.tbl_extend("force", raw, { respond = guard(raw.respond), fail = guard(raw.fail) })

  local handler = handler_for(raw.type, session, turn)
  if not handler then
    return data.fail("The plugin has no handler for " .. raw.type)
  end
  if not call(data, handler) then
    data.fail(HANDLER_FAILED)
  end
end

local function process(raw, session, turn)
  if turn.finished then
    return
  end

  local kind = raw.type
  if kind == "done" then
    return end_round(raw, session, turn)
  elseif kind == "error" then
    return finish(session, turn, raw)
  elseif kind == "permission_request" then
    return request_permission(raw, session, turn)
  elseif kind == "read_file" or kind == "write_file" then
    return request_file(raw, session, turn)
  end

  local event = raw
  local round = turn.round
  if kind == "text" then
    turn.text[#turn.text + 1] = raw.text
    round.text[#round.text + 1] = raw.text
  elseif kind == "reasoning" then
    turn.reasoning[#turn.reasoning + 1] = raw.text
    round.reasoning[#round.reasoning + 1] = raw.text
  elseif kind == "usage" then
    local fields = vim.tbl_extend("force", {}, raw)
    fields.type = nil
    round.usage = vim.tbl_extend("force", round.usage or {}, fields)
  elseif kind == "tool_call" then
    event = tool_call_event(raw, session, turn)
  elseif kind == "tool_update" then
    update_tool_call(turn, raw)
  end

  if turn.stream then
    deliver(event, session, turn)
  else
    turn.held[#turn.held + 1] = event
    -- An agent waits for the plugin's answer partway through its reply, so the call can't be held until the end
    if kind == "tool_call" and event.needs_result and session.adapter.type ~= "http" then
      flush(session, turn)
    end
  end
end

local function drain(session)
  if session.draining then
    return
  end
  session.draining = true
  while #session.queue > 0 do
    local item = table.remove(session.queue, 1)
    local ok, err = pcall(process, item.event, session, item.turn)
    if not ok then
      vim.schedule(function()
        error(err, 0)
      end)
    end
  end
  session.draining = false
end

function enqueue(event, session, turn)
  session.queue[#session.queue + 1] = { turn = turn, event = event }
  if vim.in_fast_event() then
    vim.schedule(function()
      drain(session)
    end)
  else
    drain(session)
  end
end

local function cancel_turn(session, turn)
  if turn.finished or turn.stopping then
    return
  end
  turn.stopping = true
  if turn.cancel then
    pcall(turn.cancel)
  end
  enqueue(stopped_event(), session, turn)
end

local function connect(session)
  local request = session.on.request or {}
  local connection = session.adapter.connect({
    adapter = session.adapter,
    file_requests = { read_file = request.read_file ~= nil, write_file = request.write_file ~= nil },
    mode = session.mode,
    model = session.model,
    system_prompt = session.system_prompt,
    thought_level = session.thought_level,
    tools = session.tools,
  })
  assert(type(connection) == "table", "adapter.connect must return a connection")
  session.connection = connection
  live[session] = true
  close_all_on_exit()
end

local function start(session, turn)
  if turn.finished or turn.stopping then
    return
  end

  if not session.connection then
    local ok, err = pcall(connect, session)
    if not ok then
      return emit({ type = "error", message = tostring(err) }, session, turn)
    end
  end
  send(session, turn)
end

---Start a session, which connects on its first prompt
---@param opts agentsdk.SessionOpts
---@return agentsdk.Session
function M.new(opts)
  opts = opts or {}
  local adapter = opts.adapter
  if type(adapter) ~= "table" then
    error("AgentSDK: sdk.session() needs an adapter from sdk.adapter()", 2)
  end
  if type(adapter.connect) ~= "function" then
    error("AgentSDK: adapter has no connect function", 2)
  end
  if opts.tools ~= nil then
    local ok, err = require("agentsdk.adapters.tools").validate(opts.tools)
    if not ok then
      error("AgentSDK: " .. err, 2)
    end
  end

  last_id = last_id + 1
  return setmetatable({
    adapter = adapter,
    closed = false,
    id = last_id,
    messages = {},
    mode = opts.mode,
    model = opts.model or adapter.model,
    on = opts.on or {},
    queue = {},
    system_prompt = opts.system_prompt,
    thought_level = opts.thought_level,
    tools = opts.tools and vim.deepcopy(opts.tools),
  }, Session)
end

---Send a prompt and return its task, which stops the reply when closed
---@param opts agentsdk.PromptOpts
---@return table task
function Session:prompt(opts)
  if type(opts) ~= "table" or opts.content == nil then
    error('AgentSDK: a prompt needs content, as in session:prompt({ content = "Hello" })', 2)
  end
  if self.closed then
    error("AgentSDK: the session is closed", 2)
  end
  if self.turn then
    error("AgentSDK: a reply is already in progress", 2)
  end

  local turn = new_turn(opts, self)
  self.turn = turn

  local task = vim.async.run(function()
    return vim.async.await(function(callback)
      if turn.result then
        callback(turn.result[1], turn.result[2])
      else
        turn.waiter = callback
      end
    end)
  end)

  task:on_complete(function()
    cancel_turn(self, turn)
  end)

  fire({ prompt = opts.content }, "Prompt", self)

  -- A handler could run before the plugin has the task if the request started here
  vim.schedule(function()
    start(self, turn)
  end)

  return task
end

---Send a prompt and wait for its reply, inside a vim.async task
---@async
---@param opts agentsdk.PromptOpts
---@return agentsdk.Reply?, table?
function Session:ask(opts)
  local task = self:prompt(opts)
  local turn = self.turn
  local ok, reply, err = vim.async.pawait(task)
  if ok then
    return reply, err
  end
  if turn and turn.result and turn.result[2] then
    return nil, turn.result[2]
  end
  local stopped = reply == "closed" and stopped_event() or { type = "error", message = tostring(reply) }
  stopped.prompt = opts.content
  stopped.retry = opts.content
  return nil, stopped
end

---Replace the history, which only works over HTTP
---@param messages table[]
---@return boolean ok
---@return string? err
function Session:set_messages(messages)
  if self.turn then
    error("AgentSDK: a reply is already in progress", 2)
  end
  if self.adapter.type == "acp" then
    return false, "AgentSDK: an ACP agent owns its history, so the messages were not changed"
  end
  self.messages = vim.deepcopy(messages)
  return true
end

---Stop any reply in progress and end the session
function Session:close()
  if self.closed then
    return
  end
  self.closed = true
  live[self] = nil
  if self.turn then
    cancel_turn(self, self.turn)
  end
  if self.connection then
    pcall(self.connection.close, self.connection)
    self.connection = nil
  end
end

return M
