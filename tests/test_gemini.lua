local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local function gemini(overrides)
  return vim.tbl_deep_extend("force", { base = "gemini", env = { api_key = "cmd:printf dummy-key" } }, overrides or {})
end

local function recorder()
  local log = {}
  local function record(kind)
    return function(event)
      log[#log + 1] = { kind, event }
    end
  end
  local on = {
    text = record("text"),
    reasoning = record("reasoning"),
    usage = record("usage"),
    done = record("done"),
    error = record("error"),
    request = {
      tool_call = function(call)
        log[#log + 1] = { "tool_call", call }
        call.respond("file list")
      end,
    },
  }
  return log, on
end

local function kinds(log)
  return vim.tbl_map(function(entry)
    return entry[1]
  end, log)
end

local function make(replies, opts)
  opts = opts or {}
  agentsdk.setup({ adapters = { gemini = gemini(opts.adapter) } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number])
  end
  return sdk.session({
    adapter = sdk.adapter("gemini"),
    model = opts.model,
    system_prompt = opts.system_prompt,
    on = opts.on,
    tools = opts.tools,
  })
end

---Stream a reply with one function call that has the given arguments
local function streamed_call(arguments, opts)
  opts = opts or {}
  local start = { id = opts.id, type = "function_call", name = "ls", arguments = vim.empty_dict() }
  return table.concat({
    "event: step.start",
    "data: " .. vim.json.encode({ index = 0, step = start, event_type = "step.start" }),
    "",
    "event: step.delta",
    "data: " .. vim.json.encode({
      index = 0,
      delta = { arguments = arguments, type = "arguments_delta" },
      event_type = "step.delta",
    }),
    "",
    'data: {"interaction":{"status":"completed","usage":{"total_tokens":5,"total_input_tokens":3}},"event_type":"interaction.completed"}',
  }, "\n")
end

local DONE =
  '{"status":"completed","usage":{"total_tokens":2,"total_input_tokens":1},"steps":[{"type":"model_output","content":[{"type":"text","text":"ok"}]}]}'

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fake = fake_http.install()
    end,
    post_case = function()
      fake.restore()
    end,
  },
})

T["streams text, then usage and done"] = function()
  local log, on = recorder()
  local session = make({ stub("gemini_text.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "text", "text", "usage", "done" })
  eq(reply.text, "AI works ")
  eq(reply.usage, { input_tokens = 0, output_tokens = 197 })
  -- A thought with a signature and no summary is still kept, to send back
  eq(session.messages[2], {
    role = "llm",
    content = "AI works ",
    reasoning = { content = "", _data = { format = "gemini", signature = "EvEFCu4F..." } },
  })
end

T["streams a thought summary as reasoning"] = function()
  local log, on = recorder()
  local session = make({ stub("gemini_reasoning.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "reasoning", "text", "text", "usage", "done" })
  eq(reply.reasoning, "**Evaluating the clues**\n\nI'm considering...")
  eq(reply.text, "Based on the clues provided, here is the answer to your question...")
  eq(reply.usage, { input_tokens = 62, output_tokens = 468 })
  eq(session.messages[2].reasoning, {
    content = "**Evaluating the clues**\n\nI'm considering...",
    _data = { format = "gemini", signature = "EpoGCpcGAXLI2nx/..." },
  })
end

T["thinking and a tool call"] = function()
  local log, on = recorder()
  local session = make({ stub("gemini_thinking_tool.txt"), stub("gemini_text.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "reasoning", "reasoning", "usage", "tool_call", "text", "text", "usage", "done" })
  -- A text delta inside a thought step is reasoning, not text
  eq(log[2][2].text, " Listing the files first.")
  eq(log[4][2].id, "n12wxk7h")
  eq(log[4][2].name, "run_command")
  eq(log[4][2].arguments, { cmd = "ls -la" })
  -- The signature is the adapter's, and never reaches the plugin
  eq(log[4][2]._data, nil)
  eq(reply.tool_calls[1]._data, nil)
  eq(reply.text, "AI works ")
  eq(session.messages[2], {
    role = "llm",
    content = "",
    reasoning = {
      content = "**Analyzing the Command**\n\nI've zeroed in on the core objective. Listing the files first.",
      _data = { format = "gemini", signature = "EsThought01" },
    },
    tools = {
      calls = {
        {
          id = "n12wxk7h",
          type = "function",
          ["function"] = { name = "run_command", arguments = '{"cmd":"ls -la"}' },
          _data = { format = "gemini", signature = "Eo4MCosMAR..." },
        },
      },
    },
  })
end

T["the next request sends the thought, the call and their signatures back with the result"] = function()
  local session = make(
    { stub("gemini_thinking_tool.txt"), stub("gemini_text.txt") },
    { on = select(2, recorder()), system_prompt = "Be brief" }
  )
  session:prompt({ content = "hi" }):wait(1000)

  local body = fake.calls[2].body
  eq(body.system_instruction, "Be brief")
  eq(body.input, {
    { type = "user_input", content = "hi" },
    {
      type = "thought",
      signature = "EsThought01",
      summary = {
        {
          type = "text",
          text = "**Analyzing the Command**\n\nI've zeroed in on the core objective. Listing the files first.",
        },
      },
    },
    {
      type = "function_call",
      id = "n12wxk7h",
      name = "run_command",
      arguments = { cmd = "ls -la" },
      signature = "Eo4MCosMAR...",
    },
    {
      type = "function_result",
      name = "run_command",
      call_id = "n12wxk7h",
      result = { { type = "text", text = "file list" } },
    },
  })
end

T["history: system, user, model and tool messages become input steps"] = function()
  agentsdk.setup({ adapters = { gemini = gemini() } })
  fake.on_call = function(call)
    fake_http.deliver(call, stub("gemini_text.txt"))
  end
  local session = sdk.session({ adapter = sdk.adapter("gemini"), system_prompt = "Be brief" })
  session:set_messages({
    { role = "user", content = "list" },
    {
      role = "llm",
      content = "Looking",
      -- Reasoning with no signature, e.g. from another provider, is dropped
      reasoning = { content = "unsigned" },
      tools = { calls = { { id = "a", type = "function", ["function"] = { name = "ls", arguments = "{}" } } } },
    },
    { role = "tool", content = "a.lua", tools = { call_id = "a" } },
    { role = "llm", content = "One file" },
  })
  session:prompt({ content = "thanks" }):wait(1000)

  local body = fake.calls[1].body
  eq(body.system_instruction, "Be brief")
  eq(body.input, {
    { type = "user_input", content = "list" },
    { type = "model_output", content = { { type = "text", text = "Looking" } } },
    -- A call Gemini didn't sign gets its placeholder signature
    {
      type = "function_call",
      id = "a",
      name = "ls",
      arguments = {},
      signature = "skip_thought_signature_validator",
    },
    { type = "function_result", name = "ls", call_id = "a", result = { { type = "text", text = "a.lua" } } },
    { type = "model_output", content = { { type = "text", text = "One file" } } },
    { type = "user_input", content = "thanks" },
  })
  eq(vim.json.encode(body.input[3].arguments), "{}")
end

T["a non-streaming reply goes through the same handlers"] = function()
  local log, on = recorder()
  local turn1 = vim.json.encode({
    status = "requires_action",
    usage = { total_tokens = 40, total_input_tokens = 30 },
    steps = {
      { type = "thought", signature = "EsSig", summary = { { type = "text", text = "Check the weather" } } },
      { type = "model_output", content = { { type = "text", text = "Checking" } } },
      { type = "function_call", id = "call_abc123", name = "get_weather", arguments = { location = "London" } },
    },
  })
  local session = make({ turn1, stub("gemini_complete.json") }, { on = on })
  local reply = session:prompt({ content = "hi", stream = false }):wait(1000)

  eq(kinds(log), { "usage", "reasoning", "text", "tool_call", "usage", "text", "done" })
  eq(log[4][2].arguments, { location = "London" })
  eq(reply.text, "CheckingThere are 8 paws in your house. 2 dogs × 4 paws = 8 paws.")
  eq(reply.reasoning, "Check the weather")
  eq(reply.usage, { input_tokens = 90, output_tokens = 190 })
  eq(
    session.messages[2].reasoning,
    { content = "Check the weather", _data = { format = "gemini", signature = "EsSig" } }
  )

  local body = fake.calls[2].body
  eq(body.stream, nil)
  eq(
    body.input[2],
    { type = "thought", signature = "EsSig", summary = { { type = "text", text = "Check the weather" } } }
  )
  eq(body.input[4].arguments, { location = "London" })
  eq(body.input[5].name, "get_weather")
end

T["concatenated tool arguments are read as the first object"] = function()
  local log, on = recorder()
  local session = make({ streamed_call('{"path":"a}b"}{"path":"a}b"}', { id = "c1" }), DONE }, { on = on })
  local reply, err = session:prompt({ content = "hi" }):wait(1000)

  eq(err, nil)
  eq(reply ~= nil, true)
  eq(log[2][1], "tool_call")
  eq(log[2][2].arguments, { path = "a}b" })
end

T["a call without an id gets one, used for its result too"] = function()
  local log, on = recorder()
  local session = make({ streamed_call('{"a":1}'), DONE }, { on = on })
  session:prompt({ content = "hi" }):wait(1000)

  local id = log[2][2].id
  eq(type(id), "string")
  local input = fake.calls[2].body.input
  eq(input[2].id, id)
  eq(input[3].call_id, id)
  eq(input[3].name, "ls")
end

T["body: the URL, model, store and thought summaries when streaming"] = function()
  make({ stub("gemini_text.txt") }):prompt({ content = "hi" }):wait(1000)

  local call = fake.calls[1]
  eq(call.opts.url, "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")
  eq(call.headers_text:find("x-goog-api-key: dummy-key", 1, true) ~= nil, true)
  eq(call.body.model, "gemini-3.1-pro-preview")
  eq(call.body.store, false)
  eq(call.body.stream, true)
  eq(call.body.generation_config, { thinking_summaries = "auto" })
  eq(call.body.system_instruction, nil)
end

T["body: no ?alt=sse when not streaming"] = function()
  make({ stub("gemini_complete.json") }):prompt({ content = "hi", stream = false }):wait(1000)
  eq(fake.calls[1].opts.url, "https://generativelanguage.googleapis.com/v1beta/interactions")
end

T["body: the user's thinking_summaries wins"] = function()
  make(
      { stub("gemini_text.txt") },
      { adapter = { parameters = { generation_config = { thinking_summaries = "none" } } } }
    )
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.generation_config, { thinking_summaries = "none" })
end

T["body: a model outside the list gets no thinking settings"] = function()
  make({ stub("gemini_text.txt") }, { model = "gemma-4", adapter = { parameters = { thought_level = "high" } } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.generation_config, nil)
end

T["parameters: thought_level becomes the thinking level"] = function()
  make({ stub("gemini_text.txt") }, { adapter = { parameters = { mode = "plan", thought_level = "low" } } })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.generation_config, { thinking_level = "low", thinking_summaries = "auto" })
  eq(body.thought_level, nil)
  eq(body.mode, nil)
end

T["parameters: a thought_level of default leaves the model's own level"] = function()
  make({ stub("gemini_text.txt") }, { adapter = { parameters = { thought_level = "default" } } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.generation_config, { thinking_summaries = "auto" })
end

T["the session's tools are sent in the Interactions format"] = function()
  local tool = {
    name = "read_file",
    description = "Read a file",
    parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
  }
  make({ stub("gemini_text.txt") }, { tools = { tool } }):prompt({ content = "hi" }):wait(1000)

  eq(fake.calls[1].body.tools, {
    {
      type = "function",
      name = "read_file",
      description = "Read a file",
      parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
    },
  })
end

T["an API error ends the prompt with Gemini's message"] = function()
  agentsdk.setup({ adapters = { gemini = gemini() } })
  fake.on_call = function(call)
    fake_http.deliver(call, '{"error":{"code":400,"message":"Bad key","status":"INVALID_ARGUMENT"}}', 400)
  end
  local _, err = sdk.session({ adapter = sdk.adapter("gemini") }):prompt({ content = "hi", stream = false }):wait(1000)
  eq(err.message, "Bad key")
end

return T
