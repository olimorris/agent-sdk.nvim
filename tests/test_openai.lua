local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local function extend(name, overrides)
  return vim.tbl_deep_extend("force", { base = name, env = { api_key = "cmd:printf dummy-key" } }, overrides or {})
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

local function count(log, kind)
  return #vim.tbl_filter(function(entry)
    return entry[1] == kind
  end, log)
end

local function make(replies, opts)
  opts = opts or {}
  agentsdk.setup({ adapters = { openai = opts.adapter or extend("openai") } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number])
  end
  return sdk.session({
    adapter = sdk.adapter("openai"),
    model = opts.model,
    system_prompt = opts.system_prompt,
    on = opts.on,
    tools = opts.tools,
  })
end

local done =
  '{"choices":[{"index":0,"message":{"role":"assistant","content":"Done"}}],"usage":{"prompt_tokens":5,"completion_tokens":1,"total_tokens":6}}'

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
  local session = make({ stub("openai_streaming.txt") }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(reply.text, "Dynamic, Flexible. \n\nIs there anything specific you would like to know about Ruby?")
  eq(reply.usage, { input_tokens = 394, output_tokens = 18, cache_read_input_tokens = 0 })
  eq(log[#log][1], "done")
  eq(session.messages[2], { role = "llm", content = reply.text })
end

T["a non-streaming reply goes through the same handlers"] = function()
  local session = make({ stub("openai_no_streaming.txt") }, { on = select(2, recorder()) })
  local reply = session:prompt({ content = "hi", stream = false }):wait(1000)

  eq(reply.text, "Elegant simplicity.")
  eq(reply.usage, { input_tokens = 343, output_tokens = 3, cache_read_input_tokens = 0 })
end

T["content sent as a list of parts"] = MiniTest.new_set()

-- Mistral's thinking models send this shape
local THINKING = '{"type":"thinking","thinking":[{"type":"text","text":"Two words..."}]}'

local function texts(log)
  local found = {}
  for _, entry in ipairs(log) do
    if entry[1] == "text" then
      found[#found + 1] = entry[2].text
    end
  end
  return found
end

T["content sent as a list of parts"]["streams its text and ends in done"] = function()
  local log, on = recorder()
  local text = table.concat({
    'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""}}]}',
    'data: {"choices":[{"index":0,"delta":{"content":[' .. THINKING .. "]}}]}",
    'data: {"choices":[{"index":0,"delta":{"content":[{"type":"text","text":"Elegant"},{"type":"text","text":" sim"}]}}]}',
    'data: {"choices":[{"index":0,"delta":{"content":"plicity"},"finish_reason":"stop"}]}',
    "data: [DONE]",
  }, "\n")
  local session = make({ text }, { on = on })
  local reply = session:prompt({ content = "hi" }):wait(1000)

  eq(texts(log), { "Elegant sim", "plicity" })
  eq(count(log, "done"), 1)
  eq(count(log, "error"), 0)
  eq(reply.text, "Elegant simplicity")
  eq(session.messages[2], { role = "llm", content = "Elegant simplicity" })
end

T["content sent as a list of parts"]["arrives without streaming and ends in done"] = function()
  local log, on = recorder()
  local text = '{"choices":[{"index":0,"message":{"role":"assistant","content":['
    .. THINKING
    .. ',{"type":"text","text":"Elegant simplicity"}]}}]}'
  local session = make({ text }, { on = on })
  local reply = session:prompt({ content = "hi", stream = false }):wait(1000)

  eq(texts(log), { "Elegant simplicity" })
  eq(count(log, "done"), 1)
  eq(count(log, "error"), 0)
  eq(reply.text, "Elegant simplicity")
  eq(session.messages[2], { role = "llm", content = "Elegant simplicity" })
end

T["streamed tool calls are joined by index and answered"] = function()
  local log, on = recorder()
  local session = make({ stub("openai_tools_streaming.txt"), done }, { on = on })
  local reply = session:prompt({ content = "weather?" }):wait(1000)

  eq(count(log, "tool_call"), 2)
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
end

T["the next request sends the tool calls back with their results"] = function()
  local session = make({ stub("openai_tools_streaming.txt"), done }, { on = select(2, recorder()) })
  session:prompt({ content = "weather?" }):wait(1000)

  local messages = fake.calls[2].body.messages
  eq(messages[1], { role = "user", content = "weather?" })
  eq(messages[2].role, "assistant")
  local calls = vim.tbl_map(function(call)
    return { call.id, call.type, call["function"].name, vim.json.decode(call["function"].arguments) }
  end, messages[2].tool_calls)
  eq(calls, {
    { "call_RJU6xfk0OzQF3Gg9cOFS5RY7", "function", "weather", { location = "London", units = "celsius" } },
    { "call_a9oyUMlFhnX8HvqzlfIx5Uek", "function", "weather", { location = "Paris", units = "celsius" } },
  })
  eq(messages[3], { role = "tool", content = "sunny", tool_call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7" })
  eq(messages[4], { role = "tool", content = "sunny", tool_call_id = "call_a9oyUMlFhnX8HvqzlfIx5Uek" })
end

T["a mid-stream error ends the prompt in one error"] = function()
  local log, on = recorder()
  local text = table.concat({
    'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Hel"}}]}',
    'data: {"error":{"type":"server_error","message":"The server had an error"}}',
  }, "\n")
  local reply, err = make({ text }, { on = on }):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(reply, nil)
  eq(err.message, "server_error: The server had an error")
  eq(count(log, "error"), 1)
end

T["body: the system prompt, the session's model and streaming options"] = function()
  make({ stub("openai_streaming.txt") }, { model = "gpt-5", system_prompt = "Be brief" })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.messages[1], { role = "system", content = "Be brief" })
  eq(body.model, "gpt-5")
  eq(body.stream, true)
  eq(body.stream_options, { include_usage = true })
end

T["body: the user's reasoning effort goes to a model that can reason"] = function()
  make({ stub("openai_streaming.txt") }, {
      adapter = extend("openai", { parameters = { reasoning_effort = "high" } }),
      model = "gpt-5",
    })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.reasoning_effort, "high")
end

T["body: no reasoning effort for a model that can't reason"] = function()
  make({ stub("openai_streaming.txt") }, { adapter = extend("openai", { parameters = { reasoning_effort = "high" } }) })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.model, "gpt-4.1")
  eq(body.reasoning_effort, nil)
end

T["headers: the key goes in a bearer token"] = function()
  make({ stub("openai_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  MiniTest.expect.no_equality(fake.calls[1].headers_text:find("Authorization: Bearer dummy-key", 1, true), nil)
end

T["parameters: thought_level becomes reasoning_effort and mode is dropped"] = function()
  make({ stub("openai_streaming.txt") }, {
      adapter = extend("openai", { parameters = { mode = "plan", thought_level = "high" } }),
      model = "gpt-5",
    })
    :prompt({ content = "hi" })
    :wait(1000)

  local body = fake.calls[1].body
  eq(body.reasoning_effort, "high")
  eq(body.thought_level, nil)
  eq(body.mode, nil)
end

T["extending"] = MiniTest.new_set()

T["extending"]["parse_meta turns a provider's extra fields into reasoning"] = function()
  local adapter = extend("openai", {
    url = "https://api.deepseek.com/chat/completions",
    model = "deepseek-v4-flash",
    models = { ["deepseek-v4-flash"] = {} },
    handlers = {
      response = {
        parse_meta = function(self, args)
          local reasoning = args.data.extra.reasoning_content
          if reasoning then
            args.data.output.reasoning = { content = reasoning }
          end
          return args.data
        end,
      },
    },
  })
  local reply = make({ stub("deepseek_streaming.txt") }, { adapter = adapter, on = select(2, recorder()) })
    :prompt({ content = "hi" })
    :wait(1000)

  eq(fake.calls[1].opts.url, "https://api.deepseek.com/chat/completions")
  eq(reply.text, "Elegant simplicity")
  eq(vim.startswith(reply.reasoning, "We need to explain Ruby in two words."), true)
  eq(reply.usage, { input_tokens = 9, output_tokens = 168, cache_read_input_tokens = 0 })
end

T["extending"]["opts.reasoning changes nothing in the request"] = function()
  local params = { reasoning_effort = "high" }
  make({ stub("openai_streaming.txt") }, { adapter = extend("openai", { parameters = params }) })
    :prompt({ content = "hi" })
    :wait(1000)
  make({ [2] = stub("openai_streaming.txt") }, {
      adapter = extend("openai", { parameters = params, opts = { reasoning = true } }),
    })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(#fake.calls, 2)
  eq(fake.calls[2].body, fake.calls[1].body)
end

T["extending"]["an override can call the base adapter's handler"] = function()
  local openai = require("agentsdk.adapters.http.openai")
  local adapter = extend("openai", {
    handlers = {
      request = {
        build_parameters = function(self, args)
          local params = openai.handlers.request.build_parameters(self, args)
          params.session_id = "abc"
          return params
        end,
      },
    },
  })
  make({ stub("openai_streaming.txt") }, { adapter = adapter }):prompt({ content = "hi" }):wait(1000)

  local body = fake.calls[1].body
  eq(body.session_id, "abc")
  eq(body.stream, true)
end

local READ_FILE = {
  name = "read_file",
  description = "Read a file",
  parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
}

T["the session's tools are sent in Chat Completions' format"] = function()
  local session = make(
    { stub("openai_tools_streaming.txt"), done },
    { on = select(2, recorder()), tools = { READ_FILE } }
  )
  session:prompt({ content = "weather?" }):wait(1000)

  local expected = {
    {
      type = "function",
      ["function"] = {
        name = "read_file",
        description = "Read a file",
        parameters = { type = "object", properties = { path = { type = "string" } }, required = { "path" } },
      },
    },
  }
  eq(fake.calls[1].body.tools, expected)
  eq(fake.calls[2].body.tools, expected)
end

T["a session without tools sends no tools field"] = function()
  local session = make({ stub("openai_streaming.txt") }, { on = select(2, recorder()) })
  session:prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.tools, nil)
end

T["models"] = MiniTest.new_set()

local listed = '{"object":"list","data":[{"id":"b","object":"model"},{"id":"a","object":"model"}]}'

-- Waits until the models request has been answered and its task has had a tick to finish
local function settle(count)
  vim.wait(1000, function()
    return #fake.gets >= (count or 1)
  end)
  vim.wait(50)
end

T["models"]["the first prompt replaces the list with the endpoint's models"] = function()
  fake.on_get = function(call)
    fake_http.deliver(call, listed)
  end
  local session = make({ stub("openai_streaming.txt"), stub("openai_streaming.txt") })
  local static = vim.tbl_keys(require("agentsdk.adapters.http.openai").models)
  table.sort(static)
  eq(session.adapter.capabilities.models, static)

  session:prompt({ content = "hi" }):wait(1000)
  settle()

  eq(session.adapter.capabilities.models, { "a", "b" })
  eq(session.adapter:has_model("gpt-4.1"), false)
  eq(session.adapter:has_model("a"), true)

  session:prompt({ content = "again" }):wait(1000)
  vim.wait(50)
  eq(#fake.gets, 1)
end

T["models"]["the request goes to the base URL's /models with the adapter's auth"] = function()
  fake.on_get = function(call)
    fake_http.deliver(call, listed)
  end
  make({ stub("openai_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  settle()

  local call = fake.gets[1]
  eq(call.opts.url, "https://api.openai.com/v1/models")
  eq(call.opts.method, "GET")
  MiniTest.expect.no_equality(call.headers_text:find("Authorization: Bearer dummy-key", 1, true), nil)
  eq(vim.tbl_contains(call.opts.raw, "dummy-key"), false)
end

T["models"]["an extension at another URL reports that endpoint's models"] = function()
  fake.on_get = function(call)
    fake_http.deliver(call, '{"data":[{"id":"deepseek-v4-pro"},{"id":"deepseek-v4-flash"}]}')
  end
  local session = make(
    { stub("openai_streaming.txt") },
    { adapter = extend("openai", { url = "https://api.deepseek.com/chat/completions" }) }
  )
  session:prompt({ content = "hi" }):wait(1000)
  settle()

  eq(fake.gets[1].opts.url, "https://api.deepseek.com/models")
  MiniTest.expect.no_equality(fake.gets[1].headers_text:find("Authorization: Bearer dummy-key", 1, true), nil)
  eq(session.adapter.capabilities.models, { "deepseek-v4-flash", "deepseek-v4-pro" })
end

local function keeps_static(answer)
  return function()
    fake.on_get = answer
    local log, on = recorder()
    local session = make({ stub("openai_streaming.txt") }, { on = on })
    local static = vim.deepcopy(session.adapter.capabilities.models)

    local reply, err = session:prompt({ content = "hi" }):wait(1000)
    settle()

    eq(err, nil)
    MiniTest.expect.no_equality(reply, nil)
    eq(count(log, "done"), 1)
    eq(count(log, "error"), 0)
    eq(session.adapter.capabilities.models, static)
  end
end

T["models"]["a failed request keeps the static list and the prompt completes"] = keeps_static(function(call)
  fake_http.fail(call, "Could not resolve host: api.openai.com")
end)

T["models"]["an HTTP error keeps the static list"] = keeps_static(function(call)
  fake_http.deliver(call, '{"error":{"message":"nope"}}', 401)
end)

T["models"]["unreadable JSON keeps the static list"] = keeps_static(function(call)
  fake_http.deliver(call, "<html>")
end)

T["models"]["an empty list keeps the static list"] = keeps_static(function(call)
  fake_http.deliver(call, '{"data":[]}')
end)

T["models"]["setting models turns the fetcher off"] = function()
  local session = make({ stub("openai_streaming.txt") }, { adapter = extend("openai", { models = { x = {} } }) })
  eq(session.adapter.capabilities.models, { "x" })

  session:prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(#fake.gets, 0)
  eq(session.adapter.capabilities.models, { "x" })
end

T["models"]["setting models with an explicit fetcher keeps the fetcher"] = function()
  local session = make({ stub("openai_streaming.txt") }, {
    adapter = extend("openai", {
      models = { x = {} },
      handlers = {
        lifecycle = {
          fetch_models = function()
            return { "z", "y" }
          end,
        },
      },
    }),
  })
  session:prompt({ content = "hi" }):wait(1000)
  vim.wait(1000, function()
    return session.adapter.capabilities.models[1] == "y"
  end)

  eq(session.adapter.capabilities.models, { "y", "z" })
end

T["connect"] = MiniTest.new_set()

T["connect"]["finishes once the models are fetched, and the first prompt fetches nothing"] = function()
  fake.on_get = function(call)
    fake_http.deliver(call, listed)
  end
  local session = make({ stub("openai_streaming.txt") })
  local first, second = session:connect(), session:connect()
  eq({ first:wait(1000), second:wait(1000) }, { true, true })
  eq(session.adapter.capabilities.models, { "a", "b" })
  eq(#fake.calls, 0)

  session:prompt({ content = "hi" }):wait(1000)
  eq(session:connect():wait(1000), true)
  eq({ #fake.gets, #fake.calls }, { 1, 1 })
end

T["connect"]["a failed fetch still connects, and keeps the static list"] = function()
  local session = make({})
  local static = vim.deepcopy(session.adapter.capabilities.models)
  local ok, err = session:connect():wait(1000)
  eq({ ok, err, #fake.gets }, { true, nil, 1 })
  eq(session.adapter.capabilities.models, static)
end

T["connect"]["an adapter that can't fetch sends no request"] = function()
  local session = make({}, { adapter = extend("openai", { models = { x = {} } }) })
  eq(session:connect():wait(1000), true)
  eq({ #fake.gets, #fake.calls }, { 0, 0 })
  eq(session.adapter.capabilities.models, { "x" })
end

T["connect"]["a prompt doesn't wait for the fetch"] = function()
  local pending
  fake.on_get = function(call)
    pending = call
  end
  local session = make({ stub("openai_streaming.txt") })
  local task = session:connect()
  local _, err = session:prompt({ content = "hi" }):wait(1000)
  eq({ err, task:completed(), #fake.gets }, { nil, false, 1 })

  fake_http.deliver(pending, listed)
  eq(task:wait(1000), true)
  eq(session.adapter.capabilities.models, { "a", "b" })
end

T["connect"]["closing the session stops the fetch and finishes the task"] = function()
  fake.on_get = function() end
  local session = make({})
  local task = session:connect()
  settle()
  session:close()
  local ok, err = task:wait(1000)
  eq({ ok, err }, { nil, "AgentSDK: the session was closed before it connected" })
  eq(fake.gets[1].job.killed, true)
end

T["connect"]["closing the task leaves the fetch running"] = function()
  local pending
  fake.on_get = function(call)
    pending = call
  end
  local session = make({})
  local task = session:connect()
  settle()
  task:close()
  eq(fake.gets[1].job.killed, nil)
  fake_http.deliver(pending, listed)
  eq(session:connect():wait(1000), true)
  eq({ #fake.gets, session.adapter.capabilities.models }, { 1, { "a", "b" } })
end

return T
