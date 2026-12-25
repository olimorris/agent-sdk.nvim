local M = {}

-- What a plugin sends to retry a prompt whose finished tool calls are already in the history
M.CONTINUE = "The last reply was cut off. Continue from where it stopped, without repeating finished tool calls."

M.UNANSWERED = "The prompt ended before this tool call was answered, so it may not have finished"

-- The part of a reply since the last tool results were sent. An agent's reply is all one part
---@class agentsdk.ReplyPart
---@field answered_count integer
---@field call_data table<integer, any> The adapter's opaque `_data` for each tool call, by its index
---@field is_ended boolean
---@field reasoning string[]
---@field results table<integer, table> The `tool` message that answers each tool call, by its index
---@field text string[]
---@field tool_calls table[]
---@field usage table?

-- What one prompt, or a resumed past session, adds to a session's history
---@class agentsdk.HistoryAddition
---@field is_resume boolean
---@field messages table[]
---@field prompt string|table[]|nil Nil on a resume, which replays its prompts
---@field reasoning string[]
---@field reply_part agentsdk.ReplyPart The one arriving now
---@field sends_results boolean Whether tool results go back in another HTTP request. An agent takes them mid-reply
---@field text string[]
---@field tool_calls table[]
---@field usage table?
local HistoryAddition = {}
HistoryAddition.__index = HistoryAddition

---@return agentsdk.ReplyPart
local function new_reply_part()
  return {
    answered_count = 0,
    call_data = {},
    is_ended = false,
    reasoning = {},
    results = {},
    text = {},
    tool_calls = {},
  }
end

---@param fields table
---@return agentsdk.HistoryAddition
local function new_addition(fields)
  return setmetatable(
    vim.tbl_extend("error", fields, { reply_part = new_reply_part(), reasoning = {}, text = {}, tool_calls = {} }),
    HistoryAddition
  )
end

---Start gathering what a prompt adds to the history
---@param opts { prompt: string|table[], transport: string }
---@return agentsdk.HistoryAddition
function M.new_prompt(opts)
  return new_addition({
    is_resume = false,
    messages = { { role = "user", content = opts.prompt } },
    prompt = opts.prompt,
    sends_results = opts.transport == "http",
  })
end

---Start rebuilding the conversation of a past session
---@return agentsdk.HistoryAddition
function M.new_resume()
  return new_addition({ is_resume = true, messages = {}, sends_results = false })
end

---Build the `llm` message for one part of a reply
---@param reply_part agentsdk.ReplyPart
---@param reasoning table? The adapter's own form of the reasoning, which replaces the plain text
---@return table
local function build_llm_message(reply_part, reasoning)
  local message = { role = "llm", content = table.concat(reply_part.text) }
  if #reply_part.reasoning > 0 then
    message.reasoning = { content = table.concat(reply_part.reasoning) }
  end
  if reasoning then
    message.reasoning = reasoning
  end
  if #reply_part.tool_calls > 0 then
    message.tools = { calls = {} }
    for index, tool_call in ipairs(reply_part.tool_calls) do
      message.tools.calls[index] = {
        id = tool_call.id,
        type = "function",
        ["function"] = {
          name = tool_call.name,
          arguments = vim.json.encode(tool_call.arguments or vim.empty_dict()),
        },
        _data = reply_part.call_data[index],
      }
    end
  end
  return message
end

---Add a replayed reply to the conversation, if there's anything in it
---@param addition agentsdk.HistoryAddition
local function end_replayed_reply(addition)
  local replayed = addition.reply_part
  if #replayed.text > 0 or #replayed.reasoning > 0 or #replayed.tool_calls > 0 then
    table.insert(addition.messages, build_llm_message(replayed))
  end
end

---Add a replayed prompt, and start gathering the reply to it
---@param event table
function HistoryAddition:add_prompt(event)
  end_replayed_reply(self)
  table.insert(self.messages, { role = "user", content = event.prompt })
  self.text, self.reasoning, self.tool_calls, self.usage = {}, {}, {}, nil
  self.reply_part = new_reply_part()
end

---@param event table
function HistoryAddition:add_text(event)
  table.insert(self.text, event.text)
  table.insert(self.reply_part.text, event.text)
end

---@param event table
function HistoryAddition:add_reasoning(event)
  table.insert(self.reasoning, event.text)
  table.insert(self.reply_part.reasoning, event.text)
end

---Merge token counts into those of the part arriving now
---@param event table
function HistoryAddition:add_usage(event)
  local usage = vim.tbl_extend("force", self.reply_part.usage or {}, event)
  usage.type = nil
  self.reply_part.usage = usage
end

---Count the tokens in the latest request and its part of the reply
---@return integer? count nil when the provider hasn't said
function HistoryAddition:count_tokens()
  local usage = self.reply_part.usage or {}
  if usage.input_tokens or usage.output_tokens then
    return (usage.input_tokens or 0) + (usage.output_tokens or 0)
  end
end

---Add a tool call, and return it without the adapter's opaque `_data`
---@param event table
---@return { index: integer, tool_call: table } added The index is what `add_result()` takes
function HistoryAddition:add_tool_call(event)
  local tool_call = vim.tbl_extend("force", {}, event)
  tool_call._data, tool_call.type = nil, nil

  local reply_part = self.reply_part
  local index = #reply_part.tool_calls + 1
  reply_part.tool_calls[index] = tool_call
  reply_part.call_data[index] = event._data
  table.insert(self.tool_calls, vim.deepcopy(tool_call))
  -- A copy, as a handler can change the arguments it's given
  return { index = index, tool_call = vim.deepcopy(tool_call) }
end

---Update a tool call in the reply
---@param event table
function HistoryAddition:update_tool_call(event)
  for _, tool_call in ipairs(self.tool_calls) do
    if tool_call.id == event.id then
      for field, value in pairs(event) do
        if field ~= "type" then
          tool_call[field] = value
        end
      end
    end
  end
end

---Add the plugin's answer to a tool call
---@param opts { content: any, index: integer, is_error: boolean? }
---@return table event The `tool_update` that tells the plugin
function HistoryAddition:add_result(opts)
  local reply_part = self.reply_part
  local id = reply_part.tool_calls[opts.index].id
  if self.sends_results then
    reply_part.results[opts.index] =
      { role = "tool", content = opts.content, tools = { call_id = id, is_error = opts.is_error } }
    reply_part.answered_count = reply_part.answered_count + 1
  end
  local event =
    { type = "tool_update", id = id, status = opts.is_error and "failed" or "completed", output = opts.content }
  self:update_tool_call(event)
  return event
end

---Add the finished part of the reply to the history
---@param event table
---@return boolean is_complete false when the model is waiting for tool results
function HistoryAddition:end_reply_part(event)
  if self.is_resume then
    end_replayed_reply(self)
    -- Saved messages hold what the events can't, such as a provider's reasoning signatures
    self.messages = event.messages or self.messages
    return true
  end

  local reply_part = self.reply_part
  reply_part.is_ended = true
  for field, value in pairs(reply_part.usage or {}) do
    self.usage = self.usage or {}
    self.usage[field] = type(value) == "number" and (self.usage[field] or 0) + value or value
  end
  table.insert(self.messages, build_llm_message(reply_part, event.reasoning))
  return not self.sends_results or #reply_part.tool_calls == 0
end

---Take the tool results to send, once every call is answered
---@return table[]? results What to send, in the order the calls came, or nil while there's nothing to send
function HistoryAddition:take_results()
  local reply_part = self.reply_part
  local call_count = #reply_part.tool_calls
  if not reply_part.is_ended or call_count == 0 or reply_part.answered_count < call_count then
    return nil
  end

  local results = {}
  for index in ipairs(reply_part.tool_calls) do
    local message = reply_part.results[index]
    table.insert(self.messages, message)
    table.insert(results, {
      type = "tool_result",
      tool_call_id = message.tools.call_id,
      content = message.content,
      is_error = message.tools.is_error,
    })
  end
  self.reply_part = new_reply_part()
  return results
end

---Keep all an agent sent before its prompt failed, if a tool call finished
---@param addition agentsdk.HistoryAddition
---@return boolean kept
local function keep_agent_tool_calls(addition)
  for _, tool_call in ipairs(addition.tool_calls) do
    if tool_call.status == "completed" or tool_call.status == "failed" then
      table.insert(addition.messages, build_llm_message(addition.reply_part))
      return true
    end
  end
  return false
end

---Cut a failed prompt over HTTP back to its answered tool calls
---@param addition agentsdk.HistoryAddition
---@return boolean kept
local function keep_answered_tool_calls(addition)
  local reply_part = addition.reply_part
  if reply_part.is_ended and reply_part.answered_count == 0 then
    table.remove(addition.messages)
  elseif reply_part.answered_count > 0 then
    if not reply_part.is_ended then
      -- Without its text or reasoning, as the model would read half an answer as a complete one
      local calls_only = vim.tbl_extend("force", reply_part, { reasoning = {}, text = {} })
      table.insert(addition.messages, build_llm_message(calls_only))
    end
    -- Providers reject a call with no result, so one the plugin never answered gets an error
    for index, tool_call in ipairs(reply_part.tool_calls) do
      table.insert(
        addition.messages,
        reply_part.results[index]
          or { role = "tool", content = M.UNANSWERED, tools = { call_id = tool_call.id, is_error = true } }
      )
    end
  end
  return #addition.messages > 1
end

---End a failed or stopped prompt, keeping only its finished tool calls
---@return { messages: table[], retry: string|table[]|nil } kept A resume keeps nothing, and has nothing to retry
function HistoryAddition:fail()
  if self.is_resume then
    return { messages = {} }
  end
  -- Finished tool calls may have changed the user's files, so the history must still show them
  local keep_tool_calls = self.sends_results and keep_answered_tool_calls or keep_agent_tool_calls
  if keep_tool_calls(self) then
    return { messages = self.messages, retry = M.CONTINUE }
  end
  return { messages = {}, retry = self.prompt }
end

---@return agentsdk.Reply
function HistoryAddition:build_reply()
  return {
    reasoning = #self.reasoning > 0 and table.concat(self.reasoning) or nil,
    text = table.concat(self.text),
    tool_calls = self.tool_calls,
    usage = self.usage,
  }
end

return M
