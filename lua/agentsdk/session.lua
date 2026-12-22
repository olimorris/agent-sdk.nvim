local log = require("agentsdk.log")
local mcp_servers = require("agentsdk.mcp.servers")
local parameters = require("agentsdk.adapters.parameters")
local store = require("agentsdk.store")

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
---@field emit fun(event: table) Called with what changes about the session, whether or not a reply is in progress
---@field file_requests { read_file: boolean, write_file: boolean }? The file requests the plugin answers
---@field mcp_servers table<string, agentsdk.MCP.Server>? The servers an agent should run
---@field mode string?
---@field model string?
---@field on_options fun()? Called when the connection's options may have changed
---@field system_prompt string?
---@field thought_level string?
---@field tools agentsdk.Tool[]?

---@class agentsdk.Option
---@field choices { name: string, value: string }[]
---@field id string `mode`, `model`, `thought_level`, or an agent's own id
---@field name string
---@field value string?

---@class agentsdk.SetOptionOpts
---@field id string An option's id, from `session.options`
---@field value string

---@alias agentsdk.SetOptionFn async fun(self: agentsdk.Connection, opts: agentsdk.SetOptionOpts): boolean, string?

---@class agentsdk.Connection
---@field close fun(self: agentsdk.Connection)
---@field open (async fun(self: agentsdk.Connection): boolean?, string?)? Connects before there's a request to send
---@field options (fun(self: agentsdk.Connection, settings: table): agentsdk.Option[])? Lists the current options
---@field request fun(self: agentsdk.Connection, opts: agentsdk.RequestOpts): fun()?
---@field resume (fun(self: agentsdk.Connection, opts: agentsdk.ReopenOpts): fun()?)? Reopens a past session
---@field set_option agentsdk.SetOptionFn?

---@class agentsdk.ReopenOpts
---@field emit fun(event: table) Called with each event of the past conversation
---@field id string

---@class agentsdk.RequestHandlers
---@field permission fun(data: table)?
---@field read_file fun(data: table)?
---@field tool_call fun(data: table)?
---@field write_file fun(data: table)?

---@class agentsdk.AvailableCommand
---@field description string
---@field input { hint: string? }? Set when the command takes input
---@field name string

---@class agentsdk.ContextUsage
---@field context_window integer? The most tokens the context holds, or nil when unknown
---@field used integer The tokens in the context now

---@class agentsdk.Handlers
---@field available_commands fun(data: { available_commands: agentsdk.AvailableCommand[] })?
---@field context_usage fun(data: agentsdk.ContextUsage)?
---@field done fun(data: agentsdk.Reply)?
---@field error fun(data: table)?
---@field options fun(data: { options: agentsdk.Option[] })? Called with the whole list when it changes
---@field prompt fun(data: table)? Called with each of the user's earlier prompts as a past session reopens
---@field reasoning fun(data: table)?
---@field request agentsdk.RequestHandlers?
---@field text fun(data: table)?
---@field title fun(data: { title: string? })?
---@field tool_update fun(data: table)?
---@field usage fun(data: table)?

---@class agentsdk.SessionOpts
---@field adapter agentsdk.Adapter
---@field mcp_servers string[]? The names of the MCP servers the user gave the plugin
---@field mode string?
---@field model string?
---@field on agentsdk.Handlers?
---@field save boolean? Save the session so it can be resumed. An ACP agent saves its own whatever this says
---@field system_prompt string?
---@field thought_level string?
---@field tools agentsdk.Tool[]? The tools the model can call. An ACP agent that can't call them ignores them

---@class agentsdk.PromptOpts
---@field content string|table[] The prompt, as text or a list of content blocks
---@field on agentsdk.Handlers?
---@field stream boolean?

---@class agentsdk.ResumeOpts
---@field id string A past session's id, from `sdk.past_sessions()`
---@field on agentsdk.Handlers?

---@class agentsdk.Reply
---@field reasoning string?
---@field text string
---@field tool_calls table[]
---@field usage table?

---@class agentsdk.Session
---@field adapter agentsdk.Adapter
---@field after_changes fun()? Sends the prompt that's waiting for the option changes
---@field available_commands agentsdk.AvailableCommand[] An agent's slash commands
---@field changes table[] The option changes still to be made, in order
---@field changing boolean Whether an option change is in progress
---@field closed boolean
---@field connecting table? The early connect in progress, which every `session:connect()` waits on
---@field context_usage agentsdk.ContextUsage?
---@field emit fun(event: table)? Takes what the current connection says about the session
---@field id integer
---@field mcp agentsdk.MCP.Loaded? The MCP servers' tools, once the first prompt has loaded them
---@field mcp_servers string[]?
---@field messages table[]
---@field mode string?
---@field model string?
---@field on agentsdk.Handlers
---@field options agentsdk.Option[] Empty until the session connects
---@field saved_as agentsdk.SavePlace? Where the session is saved, when the SDK saves it
---@field servers table<string, agentsdk.MCP.Server>? What `mcp_servers` names, once the first prompt has looked
---@field system_prompt string?
---@field thought_level string?
---@field title string?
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

local NOT_ALLOWED = "This tool call wasn't allowed"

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
  return { text = {}, reasoning = {}, tool_calls = {}, results = {}, mcp_calls = {}, owed = 0, answered = 0 }
end

-- Reopens a past session, whose events are the old conversation rather than a reply
---@param opts agentsdk.ResumeOpts
---@return table
local function new_resume(opts)
  return {
    resume = opts.id,
    on = opts.on or {},
    stream = true,
    finished = false,
    stopping = false,
    held = {},
    text = {},
    reasoning = {},
    tool_calls = {},
    round = new_round(),
    messages = {},
  }
end

---The plugin's tools and the MCP servers', or nil when there are none
---@param session agentsdk.Session
---@return agentsdk.Tool[]?
local function all_tools(session)
  if not session.mcp then
    return session.tools
  end
  return vim.list_extend(vim.list_extend({}, session.tools or {}), session.mcp.tools)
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
    mcp_tasks = {},
  }
  turn.request = {
    content = normalise(opts.content),
    mode = session.mode,
    model = session.model,
    stream = turn.stream,
    system_prompt = session.system_prompt,
    thought_level = session.thought_level,
    tools = all_tools(session),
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
  return turn and turn.on[kind] or session.on[kind]
end

-- What describes the session rather than one reply. Each kind is also its handler and its field on the session
local SESSION_EVENTS = { available_commands = true, context_usage = true, title = true }

---Set what's known about the session, then tell the plugin
---@param event table
---@param session agentsdk.Session
---@param turn table? The prompt or resume in progress
local function change(event, session, turn)
  local kind, data = event.type, nil
  if kind == "context_usage" then
    data = { context_window = event.context_window, used = event.used }
    session.context_usage = data
  elseif kind == "available_commands" then
    data = { available_commands = event.available_commands or {} }
    session.available_commands = data.available_commands
  else
    data = { title = event.title }
    session.title = data.title
  end
  local handler = handler_for(kind, session, turn)
  if handler then
    call(data, handler)
  end
end

---Title an HTTP session from its first prompt, as an agent titles its own
---@param messages table[]
---@param session agentsdk.Session
---@param turn table?
local function retitle(messages, session, turn)
  if session.adapter.type ~= "http" then
    return
  end
  local title = store.title_of(messages)
  if title ~= session.title then
    change({ type = "title", title = title }, session, turn)
  end
end

---Work out how full an HTTP session's context is, for the model it uses now
---@param session agentsdk.Session
---@param used integer The tokens in its latest request and reply
---@param turn table?
local function measure_context(session, used, turn)
  local models = session.adapter.models
  local model = type(models) == "table" and session.model and models[session.model]
  local meta = type(model) == "table" and model.meta or {}
  local event = {
    type = "context_usage",
    context_window = meta.context_window,
    used = used,
  }
  -- Some providers repeat the same count through a reply
  local last = session.context_usage
  if not last or last.used ~= event.used or last.context_window ~= event.context_window then
    change(event, session, turn)
  end
end

local function deliver(event, session, turn)
  -- A replayed tool call already fired its event when it ran
  if event.type == "tool_call" and not turn.resume then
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

---Save the session, if the plugin asked and the adapter doesn't keep its own
local function save(session)
  local place = session.saved_as
  if place then
    store.save(vim.tbl_extend("error", place, { messages = session.messages }))
  end
end

---@param id string
---@param options agentsdk.Option[]
---@return agentsdk.Option?
local function find_option(id, options)
  for _, option in ipairs(options) do
    if option.id == id then
      return option
    end
  end
end

---Read the connection's options again, and tell the plugin if they changed
---@param session agentsdk.Session
local function refresh_options(session)
  if session.closed then
    return
  end
  local connection, options = session.connection, {}
  if connection and type(connection.options) == "function" then
    options = connection:options({ model = session.model, thought_level = session.thought_level })
  end
  local previous = session.options
  if vim.deep_equal(previous, options) then
    return
  end
  session.options = options

  -- An agent can change its own mode or model, and changing one option can change another
  for _, id in ipairs(parameters.SHARED) do
    local before, after = find_option(id, previous), find_option(id, options)
    if before and after and before.value ~= after.value then
      session[id] = after.value
    end
  end

  local handler = handler_for("options", session, session.turn or { on = {} })
  if handler then
    call({ options = vim.deepcopy(options) }, handler)
  end
end

local function disconnect(session)
  live[session] = nil
  session.emit = nil
  if session.connection then
    pcall(session.connection.close, session.connection)
    session.connection = nil
    refresh_options(session)
  end
end

---Drop a connection that failed to open, with what it said about its session
---@param session agentsdk.Session
local function abandon(session)
  -- First, as disconnecting can run the plugin's options handler
  session.available_commands, session.context_usage, session.title = {}, nil, nil
  disconnect(session)
end

---End a resume, which adds the whole conversation to the history or none of it
---@param session agentsdk.Session
---@param turn table
---@param err? table
---@param reply? agentsdk.Reply
local function finish_resume(session, turn, err, reply)
  if reply then
    vim.list_extend(session.messages, turn.messages)
    if session.saved_as then
      session.saved_as.id = turn.resume
    end
    retitle(session.messages, session, turn)
    local handler = handler_for("done", session, turn)
    if handler then
      call(reply, handler)
    end
  else
    -- The next prompt or resume starts afresh, rather than in a half-opened session
    abandon(session)
    deliver(err, session, turn)
  end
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

  if turn.resume then
    finish_resume(session, turn, err, reply)
  elseif reply then
    vim.list_extend(session.messages, turn.messages)
    save(session)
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
      save(session)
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
  local connection, emit_change = session.connection, session.emit
  local opts = {
    emit = function(event)
      -- Still true of the session once the prompt has been stopped
      if SESSION_EVENTS[event.type] then
        return emit_change(event)
      end
      emit(event, session, turn)
    end,
  }
  local method = connection.request
  if turn.resume then
    method, opts.id = connection.resume, turn.resume
    if method == nil and session.adapter.past_sessions == store.past_sessions then
      opts.adapter, opts.cwd = session.adapter.name, vim.fn.getcwd()
      method = function(_, resume_opts)
        return store.resume(resume_opts)
      end
    end
    if type(method) ~= "function" then
      local message = ("AgentSDK: the adapter %s can't reopen past sessions"):format(tostring(session.adapter.name))
      return emit({ type = "error", message = message }, session, turn)
    end
  else
    opts.request = turn.request
  end

  local ok, cancel = pcall(method, connection, opts)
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
    tools = all_tools(session),
  }
  send(session, turn)
end

---Add a replayed reply to the conversation, if there's anything in it
---@param turn table
local function end_replayed_reply(turn)
  local round = turn.round
  if #round.text > 0 or #round.reasoning > 0 or #round.tool_calls > 0 then
    turn.messages[#turn.messages + 1] = assistant_message(round)
  end
end

---Move a replayed conversation on to the user's next prompt
---@param raw table
---@param turn table
local function next_replayed_prompt(raw, turn)
  end_replayed_reply(turn)
  turn.messages[#turn.messages + 1] = { role = "user", content = raw.prompt }
  turn.text, turn.reasoning, turn.tool_calls, turn.usage = {}, {}, {}, nil
  turn.round = new_round()
end

local function end_round(raw, session, turn)
  if turn.resume then
    end_replayed_reply(turn)
    -- Saved messages hold what the events can't, such as a provider's reasoning signatures
    turn.messages = raw.messages or turn.messages
    return finish(session, turn, nil, build_reply(turn))
  end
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
  -- After the flush, so the plugin hears about a call before it's asked to allow it
  for _, start_call in ipairs(round.mcp_calls) do
    start_call()
  end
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

local request_permission

---Run a call to an MCP server's tool, once the user or the plugin allows it
---@param opts { answer: fun(content: any, is_error: boolean?), call: table, tool: agentsdk.MCP.Tool }
---@param session agentsdk.Session
---@param turn table
local function run_mcp_call(opts, session, turn)
  local answer, tool_call, tool = opts.answer, opts.call, opts.tool
  local function run_tool()
    if turn.finished or turn.stopping then
      return
    end
    local task = vim.async.run(function()
      return tool.client:call({ arguments = tool_call.arguments, name = tool.name })
    end)
    table.insert(turn.mcp_tasks, task)
    task:on_complete(function(crash, result, err)
      -- Outside the task, as the request that follows would end with it
      vim.schedule(function()
        if result then
          answer(result.content, result.is_error or nil)
        else
          answer(tostring(err or crash), true)
        end
      end)
    end)
  end

  if tool.allowed then
    return run_tool()
  end
  request_permission({
    type = "permission_request",
    tool_call = vim.deepcopy(tool_call),
    options = {
      { id = "allow", name = "Allow", kind = "allow_once" },
      { id = "reject", name = "Reject", kind = "reject_once" },
    },
    respond = function(option_id)
      if option_id == "allow" then
        run_tool()
      else
        answer(NOT_ALLOWED, true)
      end
    end,
  }, session, turn)
end

local function tool_call_event(raw, session, turn)
  -- The adapter's opaque `_data` goes back in the history's call, and never to the plugin
  local data = raw._data
  raw = vim.tbl_extend("force", {}, raw)
  raw._data = nil
  -- An agent's call to one of the plugin's tools carries its own way to answer
  local respond, fail = raw.respond, raw.fail
  raw.respond, raw.fail = nil, nil
  local http = session.adapter.type == "http"
  local mcp_tool = http and not turn.resume and session.mcp and session.mcp.by_name[raw.name] or nil
  if mcp_tool then
    -- What agents send for an MCP tool
    raw.kind, raw.title = "other", ("%s: %s"):format(mcp_tool.client.name, mcp_tool.name)
  end
  local tool_call = vim.tbl_extend("force", {}, raw)
  tool_call.type = nil
  local round = turn.round
  local index = #round.tool_calls + 1
  round.tool_calls[index] = tool_call
  round.data = round.data or {}
  round.data[index] = data
  turn.tool_calls[#turn.tool_calls + 1] = vim.deepcopy(tool_call)

  local function ignore() end
  -- A replayed call has already run, so running it again could change the user's files
  if turn.resume or (not http and not respond) then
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

  if mcp_tool then
    table.insert(round.mcp_calls, function()
      run_mcp_call({ answer = answer, call = tool_call, tool = mcp_tool }, session, turn)
    end)
    return vim.tbl_extend("force", raw, { needs_result = false, respond = ignore, fail = ignore })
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

function request_permission(raw, session, turn)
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
  if kind == "prompt" then
    next_replayed_prompt(raw, turn)
  elseif kind == "text" then
    turn.text[#turn.text + 1] = raw.text
    round.text[#round.text + 1] = raw.text
  elseif kind == "reasoning" then
    turn.reasoning[#turn.reasoning + 1] = raw.text
    round.reasoning[#round.reasoning + 1] = raw.text
  elseif kind == "usage" then
    local fields = vim.tbl_extend("force", {}, raw)
    fields.type = nil
    round.usage = vim.tbl_extend("force", round.usage or {}, fields)
    local input, output = round.usage.input_tokens, round.usage.output_tokens
    if session.adapter.type == "http" and (input or output) then
      measure_context(session, (input or 0) + (output or 0), turn)
    end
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
    local ok, err = pcall(item.run or process, item.event, session, item.turn)
    if not ok then
      vim.schedule(function()
        error(err, 0)
      end)
    end
  end
  session.draining = false
end

local function schedule_drain(session)
  if vim.in_fast_event() then
    vim.schedule(function()
      drain(session)
    end)
  else
    drain(session)
  end
end

function enqueue(event, session, turn)
  session.queue[#session.queue + 1] = { turn = turn, event = event }
  schedule_drain(session)
end

---Queue a change to the session behind any events already waiting
---@param event table
---@param session agentsdk.Session
---@param emit_change fun(event: table) The connection it came from
local function enqueue_change(event, session, emit_change)
  session.queue[#session.queue + 1] = {
    event = event,
    run = function()
      -- A connection that has been closed no longer speaks for the session
      if session.emit == emit_change then
        change(event, session, session.turn)
      end
    end,
  }
  schedule_drain(session)
end

local function cancel_turn(session, turn)
  if turn.finished or turn.stopping then
    return
  end
  turn.stopping = true
  if turn.cancel then
    pcall(turn.cancel)
  end
  for _, task in ipairs(turn.mcp_tasks or {}) do
    task:close()
  end
  enqueue(stopped_event(), session, turn)
end

local function connect(session)
  local request = session.on.request or {}
  local function emit_change(event)
    if SESSION_EVENTS[event.type] then
      enqueue_change(event, session, emit_change)
    end
  end
  session.emit = emit_change
  local connection
  connection = session.adapter.connect({
    adapter = session.adapter,
    emit = emit_change,
    file_requests = { read_file = request.read_file ~= nil, write_file = request.write_file ~= nil },
    mcp_servers = session.servers,
    mode = session.mode,
    model = session.model,
    on_options = function()
      if session.connection == connection then
        refresh_options(session)
      end
    end,
    system_prompt = session.system_prompt,
    thought_level = session.thought_level,
    tools = session.tools,
  })
  assert(type(connection) == "table", "adapter.connect must return a connection")
  session.connection = connection
  live[session] = true
  close_all_on_exit()
  refresh_options(session)
end

---Look up the MCP servers the user gave the plugin, without starting them
---@param session agentsdk.Session
---@return boolean ok, string? err
local function find_servers(session)
  if not session.mcp_servers or session.servers then
    return true
  end
  local err
  session.servers, err = mcp_servers.find(session.mcp_servers)
  return session.servers ~= nil, err
end

---End an early connect, and tell every task waiting on it
---@param attempt table
---@param session agentsdk.Session
---@param err string?
local function finish_connecting(attempt, session, err)
  if attempt.finished then
    return
  end
  attempt.finished, attempt.err = true, err
  session.connecting = nil
  for _, waiter in ipairs(attempt.waiters) do
    waiter(err)
  end
end

---Connect a session that has no prompt to send yet
---@param attempt table
---@param session agentsdk.Session
local function start_connecting(attempt, session)
  if attempt.finished then
    return
  end

  local created = false
  local function fail(err)
    log.error(session.adapter.name, err)
    -- The next prompt connects afresh, unless one is already using this connection
    if created and not session.turn then
      abandon(session)
    end
    finish_connecting(attempt, session, err)
  end

  local found, find_err = find_servers(session)
  if not found then
    return fail(find_err)
  end
  if not session.connection then
    local ok, err = pcall(connect, session)
    if not ok then
      return fail(tostring(err))
    end
    created = true
    -- The plugin's options handler can close the session
    if attempt.finished then
      return
    end
  end

  local connection = session.connection
  if type(connection.open) ~= "function" then
    return finish_connecting(attempt, session)
  end
  attempt.task = vim.async.run(function()
    return connection:open()
  end)
  attempt.task:on_complete(function(crash, ok, err)
    vim.schedule(function()
      if attempt.finished then
        return
      end
      if ok then
        return finish_connecting(attempt, session)
      end
      local unknown = ("AgentSDK: the adapter %s couldn't connect"):format(tostring(session.adapter.name))
      fail(tostring(err or crash or unknown))
    end)
  end)
end

local function connect_and_send(session, turn)
  if turn.finished or turn.stopping then
    return
  end

  if not session.connection then
    local ok, err = pcall(connect, session)
    if not ok then
      return emit({ type = "error", message = tostring(err) }, session, turn)
    end
    -- The plugin's options handler can close the session
    if turn.finished or turn.stopping then
      return
    end
  end
  send(session, turn)
end

---Make one option change, and call back with whether it worked
---@param change table
---@param session agentsdk.Session
---@param done fun(ok: boolean, err: string?)
local function make_change(change, session, done)
  local connection, id = session.connection, change.id
  if session.closed then
    return done(false, "AgentSDK: the session was closed before the option was changed")
  end
  if not connection or (session.connecting and #session.options == 0) then
    return done(false, "AgentSDK: the session hasn't connected, so it has no options to change yet")
  end
  if not find_option(id, session.options) then
    return done(false, ("AgentSDK: the session has no %s option"):format(id))
  end

  local function apply(value)
    if vim.list_contains(parameters.SHARED, id) then
      session[id] = value
    end
    refresh_options(session)
    -- Another model can hold more or less of the same conversation
    if id == "model" and session.adapter.type == "http" and session.context_usage then
      measure_context(session, session.context_usage.used)
    end
    done(true)
  end
  -- Over HTTP, the session's settings go with every request, so there's nothing else to change
  if type(connection.set_option) ~= "function" then
    return apply(change.value)
  end

  local task = vim.async.run(function()
    return connection:set_option({ id = id, value = change.value })
  end)
  task:on_complete(function(crash, ok, result)
    vim.schedule(function()
      if ok then
        apply(result)
      else
        done(false, tostring(result or crash))
      end
    end)
  end)
end

---Make the waiting option changes in order, then send any waiting prompt
---@param session agentsdk.Session
local function run_changes(session)
  if session.changing then
    return
  end
  local change = table.remove(session.changes, 1)
  if not change then
    local resume = session.after_changes
    session.after_changes = nil
    if resume then
      resume()
    end
    return
  end

  session.changing = true
  make_change(change, session, function(ok, err)
    session.changing = false
    change.result = { ok, err }
    if change.waiter then
      change.waiter(ok, err)
    end
    run_changes(session)
  end)
end

---Send a turn, once the session's MCP servers have listed their tools
---@param session agentsdk.Session
---@param turn table
local function start(session, turn)
  if turn.finished or turn.stopping then
    return
  end
  if session.changing or #session.changes > 0 then
    session.after_changes = function()
      start(session, turn)
    end
    return
  end
  if turn.request then
    for _, id in ipairs(parameters.SHARED) do
      turn.request[id] = session[id]
    end
  end
  local found, err = find_servers(session)
  if not found then
    return emit({ type = "error", message = err }, session, turn)
  end
  -- An agent runs the servers itself
  local loads = session.servers and session.adapter.type == "http" and session.adapter.capabilities.tools
  if not loads or session.mcp or turn.resume then
    return connect_and_send(session, turn)
  end

  local task = vim.async.run(function()
    return mcp_servers.load(session.servers)
  end)
  turn.cancel = function()
    task:close()
  end
  task:on_complete(function(crash, loaded)
    vim.schedule(function()
      if turn.finished or turn.stopping then
        return
      end
      turn.cancel = nil
      if not loaded then
        return emit({ type = "error", message = "AgentSDK: " .. tostring(crash) }, session, turn)
      end
      session.mcp = loaded
      turn.request.tools = all_tools(session)
      connect_and_send(session, turn)
    end)
  end)
end

---Start a session, which connects on its first prompt or when asked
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

  if opts.mcp_servers ~= nil and not vim.islist(opts.mcp_servers) then
    error('AgentSDK: mcp_servers must be a list of names, like { "fetch" }', 2)
  end

  last_id = last_id + 1
  return setmetatable({
    adapter = adapter,
    available_commands = {},
    changes = {},
    changing = false,
    closed = false,
    id = last_id,
    mcp_servers = opts.mcp_servers and vim.deepcopy(opts.mcp_servers),
    messages = {},
    mode = opts.mode,
    model = opts.model or adapter.model,
    on = opts.on or {},
    options = {},
    queue = {},
    saved_as = opts.save and adapter.past_sessions == store.past_sessions and {
      adapter = adapter.name,
      cwd = vim.fn.getcwd(),
      id = store.new_id(),
    } or nil,
    system_prompt = opts.system_prompt,
    thought_level = opts.thought_level,
    tools = opts.tools and vim.deepcopy(opts.tools),
  }, Session)
end

---Start a prompt or a resume, and return the task that stops it when closed
---@param session agentsdk.Session
---@param turn table
---@return table task
local function run(session, turn)
  session.turn = turn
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
    cancel_turn(session, turn)
  end)

  -- A handler could run before the plugin has the task if the request started here
  vim.schedule(function()
    if not turn.resume and not turn.finished and not turn.stopping then
      retitle(vim.list_extend(vim.list_extend({}, session.messages), turn.messages), session, turn)
    end
    start(session, turn)
  end)

  return task
end

---Connect before the first prompt, and return the task that waits for it
---@return table task
function Session:connect()
  if self.closed then
    error("AgentSDK: the session is closed", 2)
  end

  local attempt = self.connecting
  if not attempt then
    attempt = { finished = false, waiters = {} }
    self.connecting = attempt
    -- Scheduled so it belongs to no task of the plugin's, as closing one mustn't stop a connection a prompt may use
    vim.schedule(function()
      start_connecting(attempt, self)
    end)
  end

  return vim.async.run(function()
    local err = vim.async.await(function(callback)
      -- A task can start after the connection it waits for has finished
      if attempt.finished then
        callback(attempt.err)
      else
        table.insert(attempt.waiters, callback)
      end
    end)
    if err then
      return nil, err
    end
    return true
  end)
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

  local task = run(self, new_turn(opts, self))
  fire({ prompt = opts.content }, "Prompt", self)
  return task
end

---Reopen a past session, so the next prompt carries on from it
---@param opts agentsdk.ResumeOpts
---@return table task
function Session:resume(opts)
  if type(opts) ~= "table" or type(opts.id) ~= "string" then
    error("AgentSDK: session:resume() needs the id of a session from sdk.past_sessions()", 2)
  end
  if self.closed then
    error("AgentSDK: the session is closed", 2)
  end
  if self.turn then
    error("AgentSDK: a reply is already in progress", 2)
  end
  if self.connection or self.connecting or #self.messages > 0 then
    error("AgentSDK: this session has already started, so resume in a new one", 2)
  end
  return run(self, new_resume(opts))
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

---Change one of the session's options, and return the task that waits for it
---@param opts agentsdk.SetOptionOpts
---@return table task
function Session:set_option(opts)
  if type(opts) ~= "table" or type(opts.id) ~= "string" or type(opts.value) ~= "string" then
    error('AgentSDK: set_option() needs an id and a value, as in { id = "model", value = "opus" }', 2)
  end
  if self.closed then
    error("AgentSDK: the session is closed", 2)
  end
  if self.turn then
    error("AgentSDK: a reply is already in progress", 2)
  end

  local change = { id = opts.id, value = opts.value }
  table.insert(self.changes, change)
  -- Scheduled so it belongs to no task of the plugin's, as closing one mustn't leave a change half made
  vim.schedule(function()
    run_changes(self)
  end)

  return vim.async.run(function()
    return vim.async.await(function(callback)
      if change.result then
        callback(change.result[1], change.result[2])
      else
        change.waiter = callback
      end
    end)
  end)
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
  -- An emptied history is a new conversation, which mustn't replace the saved one
  if self.saved_as and #messages == 0 then
    self.saved_as.id = store.new_id()
  end
  if #messages == 0 then
    self.context_usage = nil
  end
  retitle(self.messages, self)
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
  disconnect(self)
  local attempt = self.connecting
  if attempt then
    finish_connecting(attempt, self, "AgentSDK: the session was closed before it connected")
    if attempt.task then
      attempt.task:close()
    end
  end
end

return M
