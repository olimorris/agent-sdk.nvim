local M = {}

-- What a plugin sends to retry a prompt whose finished tool calls are already in the history
M.CONTINUE = "The last reply was cut off. Continue from where it stopped, without repeating finished tool calls."

M.UNANSWERED = "The prompt ended before this tool call was answered, so it may not have finished"

-- What one HTTP request has brought back so far. An agent's whole reply counts as one
---@class agentsdk.HTTPRequestReply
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
---@field http_request agentsdk.HTTPRequestReply The one in progress
---@field is_resume boolean
---@field messages table[]
---@field prompt string|table[]|nil Nil on a resume, which replays its prompts
---@field reasoning string[]
---@field sends_results boolean Whether tool results go back in another HTTP request. An agent takes them mid-reply
---@field text string[]
---@field tool_calls table[]
---@field usage table?
local HistoryAddition = {}
HistoryAddition.__index = HistoryAddition

---@return agentsdk.HTTPRequestReply
local function new_http_request()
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
    vim.tbl_extend("error", fields, { http_request = new_http_request(), reasoning = {}, text = {}, tool_calls = {} }),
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

---Build the `llm` message for what one HTTP request brought back
---@param http_request agentsdk.HTTPRequestReply
---@param reasoning table? The adapter's own form of the reasoning, which replaces the plain text
---@return table
local function build_llm_message(http_request, reasoning)
  local message = { role = "llm", content = table.concat(http_request.text) }
  if #http_request.reasoning > 0 then
    message.reasoning = { content = table.concat(http_request.reasoning) }
  end
  if reasoning then
    message.reasoning = reasoning
  end
  if #http_request.tool_calls > 0 then
    message.tools = { calls = {} }
    for index, tool_call in ipairs(http_request.tool_calls) do
      message.tools.calls[index] = {
        id = tool_call.id,
        type = "function",
        ["function"] = {
          name = tool_call.name,
          arguments = vim.json.encode(tool_call.arguments or vim.empty_dict()),
        },
        _data = http_request.call_data[index],
      }
    end
  end
  return message
end

---Add a replayed reply to the conversation, if there's anything in it
---@param addition agentsdk.HistoryAddition
local function end_replayed_reply(addition)
  local replayed = addition.http_request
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
  self.http_request = new_http_request()
end

---@param event table
function HistoryAddition:add_text(event)
  table.insert(self.text, event.text)
  table.insert(self.http_request.text, event.text)
end

---@param event table
function HistoryAddition:add_reasoning(event)
  table.insert(self.reasoning, event.text)
  table.insert(self.http_request.reasoning, event.text)
end

---Merge token counts into those of the HTTP request in progress
---@param event table
function HistoryAddition:add_usage(event)
  local usage = vim.tbl_extend("force", self.http_request.usage or {}, event)
  usage.type = nil
  self.http_request.usage = usage
end

---Count the tokens in the HTTP request in progress and its reply
---@return integer? count nil when the provider hasn't said
function HistoryAddition:count_tokens()
  local usage = self.http_request.usage or {}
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

  local http_request = self.http_request
  local index = #http_request.tool_calls + 1
  http_request.tool_calls[index] = tool_call
  http_request.call_data[index] = event._data
  table.insert(self.tool_calls, vim.deepcopy(tool_call))
  return { index = index, tool_call = tool_call }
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
  local http_request = self.http_request
  local id = http_request.tool_calls[opts.index].id
  if self.sends_results then
    http_request.results[opts.index] =
      { role = "tool", content = opts.content, tools = { call_id = id, is_error = opts.is_error } }
    http_request.answered_count = http_request.answered_count + 1
  end
  local event =
    { type = "tool_update", id = id, status = opts.is_error and "failed" or "completed", output = opts.content }
  self:update_tool_call(event)
  return event
end

---Add what the HTTP request in progress brought back, now it's done
---@param event table
---@return boolean is_complete false when the model is waiting for tool results
function HistoryAddition:end_http_request(event)
  if self.is_resume then
    end_replayed_reply(self)
    -- Saved messages hold what the events can't, such as a provider's reasoning signatures
    self.messages = event.messages or self.messages
    return true
  end

  local http_request = self.http_request
  http_request.is_ended = true
  for field, value in pairs(http_request.usage or {}) do
    self.usage = self.usage or {}
    self.usage[field] = type(value) == "number" and (self.usage[field] or 0) + value or value
  end
  table.insert(self.messages, build_llm_message(http_request, event.reasoning))
  return not self.sends_results or #http_request.tool_calls == 0
end

---Take the tool results for the next HTTP request, once every call is answered
---@return table[]? results What to send, in the order the calls came, or nil while there's nothing to send
function HistoryAddition:take_results()
  local http_request = self.http_request
  if not http_request.is_ended or http_request.answered_count < #http_request.tool_calls then
    return nil
  end

  local results = {}
  for index in ipairs(http_request.tool_calls) do
    local message = http_request.results[index]
    table.insert(self.messages, message)
    table.insert(results, {
      type = "tool_result",
      tool_call_id = message.tools.call_id,
      content = message.content,
      is_error = message.tools.is_error,
    })
  end
  self.http_request = new_http_request()
  return results
end

---Keep all an agent sent before its prompt failed, if a tool call finished
---@param addition agentsdk.HistoryAddition
---@return boolean kept
local function keep_agent_tool_calls(addition)
  for _, tool_call in ipairs(addition.tool_calls) do
    if tool_call.status == "completed" or tool_call.status == "failed" then
      table.insert(addition.messages, build_llm_message(addition.http_request))
      return true
    end
  end
  return false
end

---Cut a failed prompt over HTTP back to its answered tool calls
---@param addition agentsdk.HistoryAddition
---@return boolean kept
local function keep_answered_tool_calls(addition)
  local http_request = addition.http_request
  if http_request.is_ended and http_request.answered_count == 0 then
    table.remove(addition.messages)
  elseif http_request.is_ended then
    -- Providers reject a call with no result, so one the plugin never answered gets an error
    for index, tool_call in ipairs(http_request.tool_calls) do
      table.insert(
        addition.messages,
        http_request.results[index]
          or { role = "tool", content = M.UNANSWERED, tools = { call_id = tool_call.id, is_error = true } }
      )
    end
  end
  return #addition.messages > 1
end

---End a failed or stopped prompt, keeping only its finished tool calls
---@return { messages: table[], retry: string|table[] } kept No messages when no tool call finished
function HistoryAddition:fail()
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
