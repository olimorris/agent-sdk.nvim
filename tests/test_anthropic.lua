local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local function anthropic(overrides)
  return vim.tbl_deep_extend(
    "force",
    { base = "anthropic", env = { api_key = "cmd:printf dummy-key" } },
    overrides or {}
  )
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
        call.respond("file contents")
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
  agentsdk.setup({ adapters = { anthropic = anthropic(opts.adapter) } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number])
  end
  return sdk.session({
    adapter = sdk.adapter("anthropic"),
    model = opts.model,
    system_prompt = opts.system_prompt,
    on = opts.on,
    tools = opts.tools,
  })
end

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
  local session = make({ stub("anthropic_text.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "text", "text", "usage", "done" })
  eq(reply.text, "Hello, world")
  -- message_delta's count is a running total, so it already holds message_start's
  eq(
    reply.usage,
    { input_tokens = 25, output_tokens = 12, cache_read_input_tokens = 0, cache_creation_input_tokens = 0 }
  )
  eq(session.messages[2], { role = "llm", content = "Hello, world" })
end

T["thinking, text and a tool call"] = function()
  local log, on = recorder()
  local session = make({ stub("anthropic_thinking_tool.txt"), stub("anthropic_text.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "reasoning", "reasoning", "text", "usage", "tool_call", "text", "text", "usage", "done" })
  eq(log[5][2].name, "read_file")
  eq(log[5][2].arguments, { path = "lua/foo.lua" })
  eq(reply.reasoning, "The nil check moved above the loop.")
  eq(session.messages[2], {
    role = "llm",
    content = "Hello",
    reasoning = {
      content = "The nil check moved above the loop.",
      _data = { format = "anthropic", signature = "EqQBCkYIBxgC" },
    },
    tools = {
      calls = {
        {
          id = "toolu_01A",
          type = "function",
          ["function"] = { name = "read_file", arguments = '{"path":"lua/foo.lua"}' },
        },
      },
    },
  })
end

T["the next request sends the thinking, text and tool call back with the result"] = function()
  local _, on = recorder()
  local session = make({ stub("anthropic_thinking_tool.txt"), stub("anthropic_text.txt") }, { on = on })
  session:prompt({ content = "hi" }):wait(1000)

  local messages = fake.calls[2].body.messages
  eq(messages[1], { role = "user", content = { { type = "text", text = "hi" } } })
  eq(messages[2], {
    role = "assistant",
    content = {
      { type = "thinking", thinking = "The nil check moved above the loop.", signature = "EqQBCkYIBxgC" },
      { type = "text", text = "Hello" },
      { type = "tool_use", id = "toolu_01A", name = "read_file", input = { path = "lua/foo.lua" } },
    },
  })
  eq(messages[3], {
    role = "user",
    content = { { type = "tool_result", tool_use_id = "toolu_01A", content = "file contents", is_error = false } },
  })
end

T["a mid-stream error ends the prompt in one error and adds nothing"] = function()
  local log, on = recorder()
  local session = make({ stub("anthropic_error.txt") }, { on = on })
  local reply, err = session:prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(reply, nil)
  eq(err.message, "overloaded_error: Overloaded")
  eq(kinds(log), { "text", "error" })
  eq(session.messages, {})
end

T["a non-streaming reply goes through the same handlers"] = function()
  local log, on = recorder()
  local session = make({
    stub("anthropic_complete.json"),
    '{"type":"message","role":"assistant","content":[{"type":"text","text":"Done"}],"usage":{"input_tokens":30,"output_tokens":3}}',
  }, { on = on })
  local reply = session:prompt({ content = "hi", stream = false }):wait(1000)

  eq(kinds(log), { "usage", "reasoning", "text", "tool_call", "usage", "text", "done" })
  eq(reply.text, "HelloDone")
  eq(reply.reasoning, "The nil check moved above the loop.")
  eq(reply.usage, { input_tokens = 55, output_tokens = 88 })
  eq(session.messages[2].reasoning._data.signature, "EqQBCkYIBxgC")
end

T["a tool call with no arguments sends an object back"] = function()
  local session = make({
    '{"type":"message","role":"assistant","content":[{"type":"tool_use","id":"t","name":"ls","input":{}}],"usage":{"input_tokens":1,"output_tokens":1}}',
    '{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1,"output_tokens":1}}',
  }, { on = select(2, recorder()) })
  session:prompt({ content = "hi", stream = false }):wait(1000)

  local tool_use = fake.calls[2].body.messages[2].content[1]
  eq(tool_use.name, "ls")
  eq(vim.json.encode(tool_use.input), "{}")
end

T["unreadable tool arguments end the prompt in an error naming the tool, before any tool runs"] = function()
  local text = table.concat({
    'data: {"type":"message_start","message":{"role":"assistant","usage":{"input_tokens":1,"output_tokens":1}}}',
    'data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"w","name":"write","input":{}}}',
    'data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{}"}}',
    'data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"t","name":"ls","input":{}}}',
    'data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{oops"}}',
  }, "\n")
  local ran = 0
  local on = {
    request = {
      tool_call = function(call)
        ran = ran + 1
        call.respond("ok")
      end,
    },
  }
  local _, err = make({ text }, { on = on }):prompt({ content = "hi" }):wait(1000)
  eq(err.message, "Could not read the arguments of the tool call ls")
  eq(ran, 0)
end

T["body: the system prompt, the session's model and its max_tokens"] = function()
  make({ stub("anthropic_text.txt") }, { model = "claude-haiku-5-5", system_prompt = "Be brief" })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.system, { { type = "text", text = "Be brief" } })
  eq(body.model, "claude-haiku-5-5")
  eq(body.max_tokens, 64000)
  eq(body.thinking, { type = "adaptive" })
  eq(body.stream, true)
  eq(body.cache_control, { type = "ephemeral" })
end

T["body: the adapter's default model and no system prompt"] = function()
  make({ stub("anthropic_text.txt") }):prompt({ content = "hi" }):wait(1000)

  local body = fake.calls[1].body
  eq(body.model, "claude-sonnet-5")
  eq(body.system, nil)
end

T["body: the user can change the default model in their config"] = function()
  make({ stub("anthropic_text.txt") }, { adapter = { model = "claude-opus-5-5" } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.model, "claude-opus-5-5")
end

T["body: results for one reply's tool calls go back as one user message"] = function()
  local two_calls =
    '{"type":"message","role":"assistant","content":[{"type":"tool_use","id":"a","name":"x","input":{}},{"type":"tool_use","id":"b","name":"y","input":{}}],"usage":{"input_tokens":1,"output_tokens":1}}'
  local done =
    '{"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":1,"output_tokens":1}}'
  make({ two_calls, done }, {
      on = {
        request = {
          tool_call = function(call)
            if call.id == "a" then
              call.respond("one")
            else
              call.fail("two")
            end
          end,
        },
      },
    })
    :prompt({ content = "go", stream = false })
    :wait(1000)

  local messages = fake.calls[2].body.messages
  eq(#messages, 3)
  eq(messages[3], {
    role = "user",
    content = {
      { type = "tool_result", tool_use_id = "a", content = "one", is_error = false },
      { type = "tool_result", tool_use_id = "b", content = "two", is_error = true },
    },
  })
end

T["body: the user can turn thinking off"] = function()
  make({ stub("anthropic_text.txt") }, { adapter = { parameters = { thinking = { type = "disabled" } } } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.thinking, { type = "disabled" })
end

T["body: a model outside the list gets no thinking and the fallback max_tokens"] = function()
  make({ stub("anthropic_text.txt") }, { model = "claude-3-haiku" }):prompt({ content = "hi" }):wait(1000)

  local body = fake.calls[1].body
  eq(body.thinking, nil)
  eq(body.max_tokens, 4096)
end

T["body: a user's schema still maps to the parameters"] = function()
  make({ stub("anthropic_text.txt") }, {
      adapter = { schema = { stop_sequences = { mapping = "parameters", default = { "END" } } } },
    })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.stop_sequences, { "END" })
end

T["parameters: thought_level becomes the effort"] = function()
  make({ stub("anthropic_text.txt") }, { adapter = { parameters = { mode = "plan", thought_level = "xhigh" } } })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.output_config, { effort = "xhigh" })
  eq(body.thought_level, nil)
  eq(body.mode, nil)
end

T["parameters: a thought_level of default leaves the model's own effort"] = function()
  make({ stub("anthropic_text.txt") }, { adapter = { parameters = { thought_level = "default" } } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.output_config, nil)
end

T["parameters: no effort for a model that can't reason"] = function()
  make(
      { stub("anthropic_text.txt") },
      { model = "claude-3-haiku", adapter = { parameters = { thought_level = "high" } } }
    )
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.output_config, nil)
end

T["parameters: the session's thought_level wins over the user's"] = function()
  agentsdk.setup({ adapters = { anthropic = anthropic({ parameters = { thought_level = "low" } }) } })
  fake.on_call = function(call)
    fake_http.deliver(call, stub("anthropic_text.txt"))
  end
  sdk.session({ adapter = sdk.adapter("anthropic"), thought_level = "max" }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.output_config, { effort = "max" })
end

T["parameters: the user's model replaces the adapter's default"] = function()
  make({ stub("anthropic_text.txt") }, { adapter = { parameters = { model = "claude-opus-5-5" } } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.model, "claude-opus-5-5")
end

local READ_FILE = {
  name = "read_file",
  description = "Read a file",
  parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
}

T["the session's tools are sent in Anthropic's format"] = function()
  local session = make({ stub("anthropic_text.txt") }, { on = select(2, recorder()), tools = { READ_FILE } })
  session:prompt({ content = "hi" }):wait(1000)

  eq(fake.calls[1].body.tools, {
    {
      name = "read_file",
      description = "Read a file",
      input_schema = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
    },
  })
end

T["a session without tools sends no tools field"] = function()
  local session = make({ stub("anthropic_text.txt") }, { on = select(2, recorder()) })
  session:prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.tools, nil)
end

return T
