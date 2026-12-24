--=============================================================================
-- Turns one HTTP response into the events a session handles. It sends nothing and never waits
--=============================================================================
local adapter_utils = require("agentsdk.adapters.utils")
local adapters = require("agentsdk.adapters.http")

---@class agentsdk.HTTPResponseReader
---@field private adapter agentsdk.HTTPAdapter
---@field private emit fun(event: table)
---@field private streamed_error? string The last streamed line that held an error, without its SSE prefix
---@field private has_ended boolean Whether the closing `done` or `error` has been emitted
---@field private reasoning table[]
---@field private tools table[] The tool calls so far, which the adapter's parse_chat adds to
local Reader = {}
Reader.__index = Reader

---Read the provider's message from an error body, or use the client's
---@param err table
---@return string
local function error_message(err)
  local body = type(err.stderr) == "table" and err.stderr.body or (err.stderr ~= err.message and err.stderr or nil)
  local ok, json = pcall(vim.json.decode, body or "")
  if ok and type(json) == "table" and type(json.error) == "table" then
    local message = json.error.message or "Unknown error"
    return json.error.type and (json.error.type .. ": " .. message) or message
  end
  if type(body) == "string" and vim.trim(body) ~= "" then
    return vim.trim(err.message or "") .. vim.trim(body)
  end
  return err.message or "Unknown error"
end

---Read an error body with the adapter's parse_chat, for its own message
---@param adapter agentsdk.HTTPAdapter
---@param err table
---@return string|nil
local function adapter_error(adapter, err)
  local body = type(err.stderr) == "table" and err.stderr.body or err.stderr
  if type(body) ~= "string" or body == "" then
    return nil
  end
  local ok, result = pcall(adapters.call_handler, { adapter = adapter, args = { data = body }, name = "parse_chat" })
  if ok and type(result) == "table" and result.status == "error" and result.output then
    return tostring(result.output)
  end
end

---@param adapter agentsdk.HTTPAdapter
---@param args table
---@param name string
---@return any
local function call_handler(adapter, args, name)
  return adapters.call_handler({ adapter = adapter, args = args, name = name })
end

---Read one response with the adapter its request was sent with
---@param opts { adapter: agentsdk.HTTPAdapter, emit: fun(event: table) }
---@return agentsdk.HTTPResponseReader
function Reader.new(opts)
  return setmetatable({
    adapter = opts.adapter,
    emit = opts.emit,
    has_ended = false,
    reasoning = {},
    tools = {},
  }, Reader)
end

---@private
---@param event table The closing `done` or `error`
function Reader:_end_with(event)
  self.has_ended = true
  self.emit(event)
end

---@private
---@param err { message?: string, stderr?: string|table }
function Reader:_fail(err)
  if not self.has_ended then
    self:_end_with({ type = "error", message = adapter_error(self.adapter, err) or error_message(err) })
  end
end

---Run the adapter's response handlers on a streamed line or a whole response
---@private
---@param data string|agentsdk.HTTPResponse
function Reader:_parse(data)
  local total_tokens = call_handler(self.adapter, { data = data }, "parse_tokens")
  if type(total_tokens) == "number" then
    local temp = self.adapter.temp
    local input_tokens = temp.input_tokens or 0
    self.emit({
      type = "usage",
      input_tokens = input_tokens,
      output_tokens = total_tokens - input_tokens,
      -- Left nil when the provider doesn't report them
      cache_read_input_tokens = temp.cache_read_input_tokens,
      cache_creation_input_tokens = temp.cache_creation_input_tokens,
    })
  end

  local result = call_handler(self.adapter, { data = data, tools = self.tools }, "parse_chat")
  if result and result.extra and adapters.get_handler({ adapter = self.adapter, name = "parse_meta" }) then
    result = call_handler(self.adapter, { data = result }, "parse_meta")
  end
  if result and result.status == "error" then
    return self:_end_with({ type = "error", message = tostring(result.output or "Unknown error") })
  end

  local output = result and result.status == "success" and result.output
  if not output then
    return
  end
  if output.reasoning then
    table.insert(self.reasoning, output.reasoning)
    if output.reasoning.content and output.reasoning.content ~= "" then
      self.emit({ type = "reasoning", text = output.reasoning.content })
    end
  end
  if output.content and output.content ~= "" then
    self.emit({ type = "text", text = output.content })
  end
end

---Emit the tool calls, then `done` with the reasoning to send back
---@private
function Reader:_complete()
  local calls = #self.tools > 0 and call_handler(self.adapter, { tools = self.tools }, "format_calls") or {}
  -- Every call is read before any is emitted, so a broken one can't fail a reply whose other tools have run
  local events = {}
  for _, call in ipairs(calls) do
    local tool = call["function"]
    local ok, arguments = pcall(vim.json.decode, tool.arguments ~= "" and tool.arguments or "{}")
    if not ok then
      return self:_end_with({
        type = "error",
        message = ("Could not read the arguments of the tool call %s"):format(tool.name),
      })
    end
    -- `_data` is the adapter's own, e.g. Gemini's signature. The session keeps it for history only
    table.insert(events, {
      type = "tool_call",
      id = call.id,
      name = tool.name,
      arguments = arguments,
      _data = call._data,
    })
  end
  for _, event in ipairs(events) do
    self.emit(event)
  end
  local reasoning = #self.reasoning > 0 and call_handler(self.adapter, { data = self.reasoning }, "build_reasoning")
    or nil
  self:_end_with({ type = "done", reasoning = reasoning })
end

---Read one streamed line, and emit what it holds
---@param line string
function Reader:read_line(line)
  if self.has_ended then
    return
  end
  local cleaned = adapter_utils.clean_streamed_data(line)
  if cleaned:match('^%s*{"error"') or cleaned:match('^%s*{"type"%s*:%s*"error"') then
    -- Held back, as an error status takes priority and isn't known until the request ends
    self.streamed_error = cleaned
    return
  end
  self:_parse(line)
end

---Read how the request ended, and emit the rest of the events
---@param ending { err?: { message?: string, stderr?: string }, response?: agentsdk.HTTPResponse }
function Reader:finish(ending)
  local response = ending.response
  if not response then
    return self:_fail(ending.err or {})
  end

  if not self.adapter.opts.stream and not vim.tbl_isempty(response) then
    self:_parse(response)
  end
  call_handler(self.adapter, { data = response }, "on_exit")

  if self.has_ended then
    return
  end
  if response.status and response.status >= 400 then
    return self:_fail({ message = ("%d error: "):format(response.status), stderr = response })
  end
  if self.streamed_error then
    return self:_fail({ message = "Request failed", stderr = self.streamed_error })
  end
  self:_complete()
end

return Reader
