local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local function extend(overrides)
  return vim.tbl_deep_extend(
    "force",
    { base = "openai_responses", env = { api_key = "cmd:printf dummy-key" } },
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
        call.respond("sunny")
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
  agentsdk.setup({ adapters = { openai_responses = opts.adapter or extend() } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number])
  end
  return sdk.session({
    adapter = sdk.adapter("openai_responses"),
    model = opts.model,
    system_prompt = opts.system_prompt,
    on = opts.on or select(2, recorder()),
    tools = opts.tools,
  })
end

local done = table.concat({
  "event: response.output_text.delta",
  'data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"content_index":0,"delta":"Done"}',
  "",
  "event: response.completed",
  'data: {"type":"response.completed","response":{"id":"resp_1","object":"response","status":"completed","output":[{"id":"msg_1","type":"message","status":"completed","role":"assistant","content":[{"type":"output_text","text":"Done"}]}],"usage":{"input_tokens":5,"output_tokens":1,"total_tokens":6}}}',
  "",
}, "\n")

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

T["posts to the Responses API with a bearer token"] = function()
  make({ stub("openai_responses_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].opts.url, "https://api.openai.com/v1/responses")
  MiniTest.expect.no_equality(fake.calls[1].headers_text:find("Authorization: Bearer dummy-key", 1, true), nil)
end

T["streams text, then usage and done"] = function()
  local log, on = recorder()
  local session = make({ stub("openai_responses_streaming.txt") }, { model = "gpt-4.1", on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "text", "text", "text", "usage", "done" })
  eq(reply.text, "Dynamic, Flexible. \n\nAnything else about Ruby?")
  eq(reply.usage, { input_tokens = 394, output_tokens = 18, cache_read_input_tokens = 0 })
  eq(reply.reasoning, nil)
  eq(session.messages[2], { role = "llm", content = reply.text })
end

T["a non-streaming reply goes through the same handlers"] = function()
  local session = make({ stub("openai_responses_no_streaming.json") }, { model = "gpt-4.1" })
  local reply = session:prompt({ content = "hi", stream = false }):wait(1000)

  eq(fake.calls[1].body.stream, nil)
  eq(reply.text, "Dynamic, Flexible. \n\nAnything else about Ruby?")
  eq(reply.usage, { input_tokens = 394, output_tokens = 18, cache_read_input_tokens = 0 })
  eq(session.messages[2], { role = "llm", content = reply.text })
end

T["streamed function calls fire tool calls with decoded arguments"] = function()
  local log, on = recorder()
  local session = make({ stub("openai_responses_tools_streaming.txt"), done }, { on = on })
  local reply = session:prompt({ content = "weather?" }):wait(1000)

  local calls = vim.tbl_map(
    function(entry)
      return { entry[2].id, entry[2].name, entry[2].arguments }
    end,
    vim.tbl_filter(function(entry)
      return entry[1] == "tool_call"
    end, log)
  )
  eq(calls, {
    { "call_RJU6xfk0OzQF3Gg9cOFS5RY7", "weather", { location = "London", units = "celsius" } },
    { "call_a9oyUMlFhnX8HvqzlfIx5Uek", "weather", { location = "Paris", units = "celsius" } },
  })
  eq(reply.text, "Done")
  eq(reply.usage, { input_tokens = 484, output_tokens = 54, cache_read_input_tokens = 0 })
end

T["the next request sends the function calls back with their outputs"] = function()
  make({ stub("openai_responses_tools_streaming.txt"), done }):prompt({ content = "weather?" }):wait(1000)

  local input = fake.calls[2].body.input
  eq(#input, 5)
  eq(input[1], { role = "user", content = "weather?" })
  eq(input[2].type, "function_call")
  eq(input[2].call_id, "call_RJU6xfk0OzQF3Gg9cOFS5RY7")
  eq(input[2].name, "weather")
  eq(vim.json.decode(input[2].arguments), { location = "London", units = "celsius" })
  eq(input[3].call_id, "call_a9oyUMlFhnX8HvqzlfIx5Uek")
  eq(input[4], { type = "function_call_output", call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7", output = "sunny" })
  eq(input[5], { type = "function_call_output", call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek", output = "sunny" })
end

T["reasoning"] = MiniTest.new_set()

T["reasoning"]["streams reasoning, then text, and stores the encrypted content"] = function()
  local log, on = recorder()
  local session = make({ stub("openai_responses_reasoning_streaming.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(kinds(log), { "reasoning", "reasoning", "text", "text", "usage", "done" })
  eq(reply.text, "Elegant simplicity.")
  eq(reply.reasoning, "**Picking two words**\n\nRuby is known for being elegant and simple.")
  eq(reply.usage, { input_tokens = 12, output_tokens = 140, cache_read_input_tokens = 0 })
  eq(session.messages[2].reasoning, {
    content = "**Picking two words**\n\nRuby is known for being elegant and simple.",
    _data = { format = "openai_responses", id = "rs_reason01", encrypted_content = "gAAAAABencrypted-reasoning-blob==" },
  })
end

T["reasoning"]["the next request sends the reasoning back as an input item"] = function()
  local session = make({ stub("openai_responses_reasoning_streaming.txt"), done })
  session:prompt({ content = "hi" }):wait(1000)
  session:prompt({ content = "again" }):wait(1000)

  eq(fake.calls[2].body.input, {
    { role = "user", content = "hi" },
    {
      type = "reasoning",
      id = "rs_reason01",
      encrypted_content = "gAAAAABencrypted-reasoning-blob==",
      summary = {
        { type = "summary_text", text = "**Picking two words**\n\nRuby is known for being elegant and simple." },
      },
    },
    { role = "assistant", content = "Elegant simplicity." },
    { role = "user", content = "again" },
  })
end

T["reasoning"]["a non-streaming reply gives the same reasoning"] = function()
  local text = stub("openai_responses_reasoning_streaming.txt")
  local body = text:match('data: ({"type":"response.completed".-)\n'):match('"response":(.*)}$')
  local session = make({ body })
  local reply = session:prompt({ content = "hi", stream = false }):wait(1000)

  eq(reply.text, "Elegant simplicity.")
  eq(reply.reasoning, "**Picking two words**\n\nRuby is known for being elegant and simple.")
  eq(
    session.messages[2].reasoning._data,
    { format = "openai_responses", id = "rs_reason01", encrypted_content = "gAAAAABencrypted-reasoning-blob==" }
  )
end

T["reasoning"]["reasoning without encrypted content isn't sent back"] = function()
  local session = make({ done })
  session:set_messages({
    { role = "user", content = "hi" },
    { role = "llm", content = "Hello", reasoning = { content = "From another endpoint" } },
  })
  session:prompt({ content = "again" }):wait(1000)

  eq(fake.calls[1].body.input, {
    { role = "user", content = "hi" },
    { role = "assistant", content = "Hello" },
    { role = "user", content = "again" },
  })
end

T["a mid-stream error ends the prompt in one error"] = function()
  local log, on = recorder()
  local text = table.concat({
    "event: response.output_text.delta",
    'data: {"type":"response.output_text.delta","item_id":"msg_1","output_index":0,"content_index":0,"delta":"Hel"}',
    "",
    "event: error",
    'data: {"type":"error","sequence_number":2,"error":{"type":"server_error","code":"server_error","message":"The server had an error","param":null}}',
    "",
  }, "\n")
  local reply, err = make({ text }, { on = on }):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(reply, nil)
  eq(err.message, "server_error: The server had an error")
  eq(#vim.tbl_filter(function(entry)
    return entry[1] == "error"
  end, log), 1)
end

T["body"] = MiniTest.new_set()

T["body"]["the system prompt, store, the session's model and streaming"] = function()
  make({ stub("openai_responses_streaming.txt") }, { model = "gpt-4.1", system_prompt = "Be brief" })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.instructions, "Be brief")
  eq(body.input, { { role = "user", content = "hi" } })
  eq(body.store, false)
  eq(body.model, "gpt-4.1")
  eq(body.stream, true)
  eq(body.include, nil)
  eq(body.reasoning, nil)
end

T["body"]["no instructions without a system prompt"] = function()
  make({ stub("openai_responses_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.instructions, nil)
end

T["body"]["a model that can reason asks for encrypted reasoning and a summary"] = function()
  make({ stub("openai_responses_streaming.txt") }, { model = "gpt-5" }):prompt({ content = "hi" }):wait(1000)

  local body = fake.calls[1].body
  eq(body.model, "gpt-5")
  eq(body.include, { "reasoning.encrypted_content" })
  eq(body.reasoning, { summary = "auto" })
end

T["body"]["thought_level becomes reasoning.effort and mode is dropped"] = function()
  make({ stub("openai_responses_streaming.txt") }, {
      adapter = extend({ parameters = { mode = "plan", thought_level = "high" } }),
      model = "gpt-5",
    })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.reasoning, { effort = "high", summary = "auto" })
  eq(body.thought_level, nil)
  eq(body.mode, nil)
end

T["body"]["no reasoning for a model that can't reason"] = function()
  make({ stub("openai_responses_streaming.txt") }, {
      adapter = extend({ parameters = { thought_level = "high" } }),
      model = "gpt-4.1",
    })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.reasoning, nil)
  eq(body.thought_level, nil)
end

local READ_FILE = {
  name = "read_file",
  description = "Read a file",
  parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
}

T["body"]["the session's tools are sent in the Responses format"] = function()
  make({ stub("openai_responses_tools_streaming.txt"), done }, { tools = { READ_FILE } })
    :prompt({ content = "weather?" })
    :wait(1000)

  local expected = {
    {
      type = "function",
      name = "read_file",
      description = "Read a file",
      parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
    },
  }
  eq(fake.calls[1].body.tools, expected)
  eq(fake.calls[2].body.tools, expected)
end

T["body"]["a session without tools sends no tools field"] = function()
  make({ stub("openai_responses_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.tools, nil)
end

return T
