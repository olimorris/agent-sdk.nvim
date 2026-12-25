-- The reader on its own: an adapter and lines go in, and events come out. No session, and nothing is sent
local Reader = require("agentsdk.http.response_reader")
local adapter_utils = require("agentsdk.adapters.utils")

local eq = MiniTest.expect.equality

---Make an adapter that records its calls and returns what each line says
---@param opts? { stream?: boolean }
---@return table adapter, string[] calls
local function recording_adapter(opts)
  opts = opts or {}
  local calls = {}

  local function decode(data)
    local ok, json = pcall(vim.json.decode, adapter_utils.clean_streamed_data(data))
    return ok and type(json) == "table" and json or {}
  end

  local adapter = {
    name = "recording",
    opts = { stream = opts.stream ~= false },
    temp = {},
    handlers = {
      lifecycle = {
        on_exit = function(_, args)
          table.insert(calls, "on_exit " .. tostring(args.data.status))
        end,
      },
      request = {
        build_reasoning = function(_, args)
          table.insert(calls, "build_reasoning")
          local parts = vim.tbl_map(function(part)
            return part.content or ""
          end, args.data)
          return { content = table.concat(parts) }
        end,
      },
      response = {
        parse_tokens = function(self, args)
          table.insert(calls, "parse_tokens")
          local json = decode(args.data)
          self.temp.input_tokens = json.input
          self.temp.cache_read_input_tokens = json.cached
          return json.total
        end,
        parse_chat = function(_, args)
          table.insert(calls, "parse_chat")
          local json = decode(args.data)
          if json.tool then
            table.insert(args.tools, json.tool)
          end
          if json.failed then
            return { status = "error", output = json.failed }
          end
          return {
            status = "success",
            extra = json.extra,
            output = { content = json.text, reasoning = json.reasoning and { content = json.reasoning } },
          }
        end,
        parse_meta = function(_, args)
          table.insert(calls, "parse_meta")
          args.data.output.reasoning = { content = args.data.extra }
          return args.data
        end,
      },
      tools = {
        format_calls = function(_, args)
          table.insert(calls, "format_calls")
          return vim.tbl_map(function(tool)
            return {
              id = tool.id,
              ["function"] = { name = tool.name, arguments = tool.arguments },
              _data = tool.signature and { signature = tool.signature },
            }
          end, args.tools)
        end,
      },
    },
  }
  return adapter, calls
end

---Read the lines, then the ending, and list every event
---@param opts { adapter?: table, ending?: table, lines?: string[] }
---@return table[]
local function read(opts)
  local events = {}
  local reader = Reader.new({
    adapter = opts.adapter or recording_adapter(),
    emit = function(event)
      table.insert(events, event)
    end,
  })
  for _, line in ipairs(opts.lines or {}) do
    reader:read_line(line)
  end
  reader:finish(opts.ending or { response = { status = 200, headers = {}, body = "" } })
  return events
end

local function tool_line(id, arguments, signature)
  return "data: "
    .. vim.json.encode({ tool = { id = id, name = "tool_" .. id, arguments = arguments, signature = signature } })
end

local T = MiniTest.new_set()

T["text is emitted as each line is read"] = function()
  local events = {}
  local reader = Reader.new({
    adapter = recording_adapter(),
    emit = function(event)
      table.insert(events, event)
    end,
  })

  reader:read_line('data: {"text":"Hello"}')
  eq(events, { { type = "text", text = "Hello" } })
  reader:read_line("")
  reader:read_line('data: {"text":", world"}')
  eq(#events, 2)
  reader:finish({ response = { status = 200, headers = {}, body = "" } })
  eq(events, { { type = "text", text = "Hello" }, { type = "text", text = ", world" }, { type = "done" } })
end

T["usage comes before reasoning, and reasoning before text"] = function()
  eq(read({ lines = { 'data: {"text":"Hi","reasoning":"Hmm","total":10,"input":7,"cached":5}' } }), {
    { type = "usage", input_tokens = 7, output_tokens = 3, cache_read_input_tokens = 5 },
    { type = "reasoning", text = "Hmm" },
    { type = "text", text = "Hi" },
    { type = "done", reasoning = { content = "Hmm" } },
  })
end

T["parse_meta changes the result when there's extra"] = function()
  local adapter, calls = recording_adapter()
  local events = read({ adapter = adapter, lines = { 'data: {"text":"Hi","extra":"Hmm"}' } })

  eq(events, {
    { type = "reasoning", text = "Hmm" },
    { type = "text", text = "Hi" },
    { type = "done", reasoning = { content = "Hmm" } },
  })
  eq(calls, { "parse_tokens", "parse_chat", "parse_meta", "on_exit 200", "build_reasoning" })
end

T["reasoning with no text is kept for done, not emitted"] = function()
  eq(read({ lines = { 'data: {"reasoning":""}' } }), { { type = "done", reasoning = { content = "" } } })
end

T["tool calls are emitted at the end, with their arguments decoded"] = function()
  eq(read({ lines = { tool_line("1", '{"city":"Leeds"}', "sig"), tool_line("2", ""), 'data: {"text":"Hi"}' } }), {
    { type = "text", text = "Hi" },
    { type = "tool_call", id = "1", name = "tool_1", arguments = { city = "Leeds" }, _data = { signature = "sig" } },
    { type = "tool_call", id = "2", name = "tool_2", arguments = {} },
    { type = "done" },
  })
end

T["one tool call with unreadable arguments gives an error and no tool_call"] = function()
  eq(read({ lines = { tool_line("1", "{}"), tool_line("2", '{"city":') } }), {
    { type = "error", message = "Could not read the arguments of the tool call tool_2" },
  })
end

T["a parse_chat error ends the reply, and no later line is parsed"] = function()
  local adapter, calls = recording_adapter()
  local events = read({
    adapter = adapter,
    lines = {
      'data: {"text":"Hi"}',
      'data: {"failed":"overloaded"}',
      'data: {"text":"more"}',
      'data: {"error":{"message":"late"}}',
    },
    ending = { response = { status = 500, headers = {}, body = "" } },
  })

  eq(events, { { type = "text", text = "Hi" }, { type = "error", message = "overloaded" } })
  eq(calls, { "parse_tokens", "parse_chat", "parse_tokens", "parse_chat", "on_exit 500" })
end

T["a streamed error is held back until the end, and the last one wins"] = MiniTest.new_set({
  parametrize = { { 'data: {"error":%s}' }, { 'data: {"type":"error","error":%s}' } },
}, {
  function(line)
    local events = read({
      lines = {
        line:format('{"type":"first","message":"one"}'),
        'data: {"text":"Hi"}',
        line:format('{"type":"second","message":"two"}'),
      },
    })
    eq(events, { { type = "text", text = "Hi" }, { type = "error", message = "second: two" } })
  end,
})

T["an HTTP error status takes priority over a streamed error"] = function()
  local events = read({
    lines = { 'data: {"error":{"message":"streamed"}}' },
    ending = { response = { status = 429, headers = {}, body = '{"error":{"type":"rate_limit","message":"slow"}}' } },
  })
  eq(events, { { type = "error", message = "rate_limit: slow" } })
end

T["an HTTP error with no JSON to read is shown with its status"] = MiniTest.new_set({
  parametrize = { { "Bad gateway", "502 error:Bad gateway" }, { "", "502 error: " } },
}, {
  function(body, message)
    local events = read({ ending = { response = { status = 502, headers = {}, body = body } } })
    eq(events, { { type = "error", message = message } })
  end,
})

T["an error's message comes from parse_chat first"] = function()
  local body = '{"failed":"the adapter\'s own","error":{"message":"the body\'s"}}'
  local events = read({ ending = { response = { status = 400, headers = {}, body = body } } })
  eq(events, { { type = "error", message = "the adapter's own" } })
end

T["a curl failure is an error, and on_exit doesn't run"] = function()
  local adapter, calls = recording_adapter()
  local events = read({
    adapter = adapter,
    lines = { 'data: {"text":"Hi"}' },
    ending = { err = { message = "Could not resolve host", stderr = "Could not resolve host", exit = 6 } },
  })

  eq(events, { { type = "text", text = "Hi" }, { type = "error", message = "Could not resolve host" } })
  -- The last parse_chat looks for the adapter's own message
  eq(calls, { "parse_tokens", "parse_chat", "parse_chat" })
end

T["a curl failure after the reply has ended emits nothing more"] = function()
  local events = read({
    lines = { 'data: {"failed":"overloaded"}' },
    ending = { err = { message = "timed out", stderr = "timed out", exit = 28 } },
  })
  eq(events, { { type = "error", message = "overloaded" } })
end

T["a response that wasn't streamed gives the same events, once"] = function()
  local adapter, calls = recording_adapter({ stream = false })
  local body = vim.json.encode({
    text = "Hi",
    reasoning = "Hmm",
    total = 10,
    input = 7,
    tool = { id = "1", name = "tool_1", arguments = "{}" },
  })
  local events = read({ adapter = adapter, ending = { response = { status = 200, headers = {}, body = body } } })

  eq(events, {
    { type = "usage", input_tokens = 7, output_tokens = 3 },
    { type = "reasoning", text = "Hmm" },
    { type = "text", text = "Hi" },
    { type = "tool_call", id = "1", name = "tool_1", arguments = {} },
    { type = "done", reasoning = { content = "Hmm" } },
  })
  eq(calls, { "parse_tokens", "parse_chat", "on_exit 200", "format_calls", "build_reasoning" })
end

T["an empty response that wasn't streamed isn't parsed"] = function()
  local adapter, calls = recording_adapter({ stream = false })
  eq(read({ adapter = adapter, ending = { response = {} } }), { { type = "done" } })
  eq(calls, { "on_exit nil" })
end

T["on_exit runs once, after the last parse_chat and before format_calls"] = function()
  local adapter, calls = recording_adapter()
  read({ adapter = adapter, lines = { tool_line("1", "{}"), 'data: {"text":"Hi"}' } })
  eq(calls, { "parse_tokens", "parse_chat", "parse_tokens", "parse_chat", "on_exit 200", "format_calls" })
end

return T
