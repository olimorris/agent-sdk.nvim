-- A chat one HTTP adapter wrote, tool round included, sent through another with set_messages()
local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local OPENAI_DONE =
  '{"choices":[{"index":0,"message":{"role":"assistant","content":"Done"}}],"usage":{"prompt_tokens":5,"completion_tokens":1,"total_tokens":6}}'

local WEATHER_CALLS = {
  { id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7", name = "weather", arguments = { location = "London", units = "celsius" } },
  { id = "call_a9oyUMlFhnX8HvqzlfIx5Uek", name = "weather", arguments = { location = "Paris", units = "celsius" } },
}

---Each writer runs its tool stub, then finishes the turn with a reply that carries reasoning where it can
---`calls` is the tool round each stub holds, worked out by hand from the stub
local ADAPTERS = {
  openai = {
    source = { "openai_tools_streaming.txt", OPENAI_DONE },
    reply = OPENAI_DONE,
    calls = WEATHER_CALLS,
  },
  openai_responses = {
    source = { "openai_responses_tools_streaming.txt", "openai_responses_reasoning_streaming.txt" },
    reply = "openai_responses_streaming.txt",
    calls = WEATHER_CALLS,
  },
  gemini = {
    source = { "gemini_thinking_tool.txt", "gemini_text.txt" },
    reply = "gemini_text.txt",
    calls = { { id = "n12wxk7h", name = "run_command", arguments = { cmd = "ls -la" } } },
  },
  anthropic = {
    source = { "anthropic_thinking_tool.txt", "anthropic_text.txt" },
    reply = "anthropic_text.txt",
    calls = { { id = "toolu_01A", name = "read_file", arguments = { path = "lua/foo.lua" } } },
  },
}

local NAMES = { "openai", "openai_responses", "gemini", "anthropic" }

local function reply_text(name)
  return name:sub(1, 1) == "{" and name or stub(name)
end

local function open(name, replies)
  agentsdk.setup({ adapters = { [name] = { base = name, env = { api_key = "cmd:printf dummy-key" } } } })
  local offset = #fake.calls
  fake.on_call = function(call, number)
    fake_http.deliver(call, reply_text(replies[number - offset]))
  end
  return sdk.session({
    adapter = sdk.adapter(name),
    on = {
      request = {
        tool_call = function(call)
          call.respond("result of " .. call.id)
        end,
      },
    },
  })
end

---Run a real tool round on the writer and return the history it kept
local function history(writer)
  local session = open(writer, ADAPTERS[writer].source)
  local _, err = session:prompt({ content = "go" }):wait(1000)
  eq(err, nil)
  local messages = session.messages
  session:close()

  -- A user prompt, the assistant's tool calls, a result for each, and a final reply
  local n = #ADAPTERS[writer].calls
  local roles = vim.tbl_map(function(m)
    return m.role
  end, messages)
  local expected = { "user", "llm" }
  for _ = 1, n do
    expected[#expected + 1] = "tool"
  end
  expected[#expected + 1] = "llm"
  eq(roles, expected)
  eq(#messages[2].tools.calls, n)
  eq(messages[#messages].tools, nil)
  return messages
end

---Send the writer's history through the reader and return the body's messages
local function read(reader, messages)
  local session = open(reader, { ADAPTERS[reader].reply })
  eq(session:set_messages(messages), true)
  local _, err = session:prompt({ content = "next" }):wait(1000)
  eq(err, nil)
  session:close()
  local body = fake.calls[#fake.calls].body
  return body.messages or body.input
end

---Every string held in the history's opaque `_data`
local function opaque_strings(messages)
  local found = {}
  local function collect(value)
    if type(value) == "string" then
      found[#found + 1] = value
    elseif type(value) == "table" then
      for _, v in pairs(value) do
        collect(v)
      end
    end
  end
  for _, m in ipairs(messages) do
    collect(m.reasoning and m.reasoning._data)
    for _, call in ipairs(m.tools and m.tools.calls or {}) do
      collect(call._data)
    end
  end
  return found
end

local function walk(value, visit)
  if type(value) ~= "table" then
    return visit(value)
  end
  visit(value)
  for k, v in pairs(value) do
    visit(k)
    walk(v, visit)
  end
end

---The tool round as the reader's API states it: calls with decoded arguments, and the call each result answers
---Arguments are checked for the encoding the API expects on the way
local EXTRACT = {
  openai = function(messages)
    local calls, results = {}, {}
    for _, m in ipairs(messages) do
      for _, call in ipairs(m.tool_calls or {}) do
        eq(type(call["function"].arguments), "string")
        table.insert(calls, {
          id = call.id,
          name = call["function"].name,
          arguments = vim.json.decode(call["function"].arguments),
        })
      end
      if m.role == "tool" then
        table.insert(results, m.tool_call_id)
      end
    end
    return calls, results
  end,

  openai_responses = function(input)
    local calls, results = {}, {}
    for _, item in ipairs(input) do
      if item.type == "function_call" then
        eq(type(item.arguments), "string")
        table.insert(calls, { id = item.call_id, name = item.name, arguments = vim.json.decode(item.arguments) })
      elseif item.type == "function_call_output" then
        table.insert(results, item.call_id)
      end
    end
    return calls, results
  end,

  anthropic = function(messages)
    local calls, results = {}, {}
    for i, m in ipairs(messages) do
      for _, block in ipairs(type(m.content) == "table" and m.content or {}) do
        if block.type == "tool_use" then
          eq(m.role, "assistant")
          eq(type(block.input), "table")
          table.insert(calls, { id = block.id, name = block.name, arguments = block.input })
          -- The result belongs in the very next message, from the user
          local answered = false
          local after = messages[i + 1]
          eq(after.role, "user")
          for _, b in ipairs(after.content) do
            answered = answered or (b.type == "tool_result" and b.tool_use_id == block.id)
          end
          eq(answered, true)
        elseif block.type == "tool_result" then
          table.insert(results, block.tool_use_id)
        end
      end
    end
    return calls, results
  end,

  gemini = function(input)
    local calls, results, names = {}, {}, {}
    for _, step in ipairs(input) do
      if step.type == "function_call" then
        eq(type(step.arguments), "table")
        table.insert(calls, { id = step.id, name = step.name, arguments = step.arguments })
        names[step.id] = step.name
      elseif step.type == "function_result" then
        -- Gemini pairs a result by name as well as id
        eq(step.name, names[step.call_id])
        table.insert(results, step.call_id)
      end
    end
    return calls, results
  end,
}

---Reasoning blocks in each API's terms
local function is_reasoning(value)
  if type(value) ~= "table" then
    return false
  end
  return value.reasoning ~= nil
    or value.reasoning_opaque ~= nil
    or value.type == "thinking"
    or value.type == "redacted_thinking"
    or value.type == "thought"
    or value.type == "reasoning"
end

local function ids(calls)
  return vim.tbl_map(function(call)
    return call.id
  end, calls)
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

local pairs_list = {}
for _, writer in ipairs(NAMES) do
  for _, reader in ipairs(NAMES) do
    if writer ~= reader then
      pairs_list[#pairs_list + 1] = { writer, reader }
    end
  end
end

T["history"] = MiniTest.new_set({ parametrize = pairs_list })

T["history"]["pairs each tool call with its result and keeps the arguments"] = function(writer, reader)
  local calls, results = EXTRACT[reader](read(reader, history(writer)))

  eq(calls, ADAPTERS[writer].calls)
  eq(results, ids(ADAPTERS[writer].calls))
end

T["history"]["carries no reasoning or opaque data from another adapter"] = function(writer, reader)
  local messages = history(writer)
  local foreign = opaque_strings(messages)
  -- Every writer but Chat Completions keeps opaque data, so the leak check below has something to find
  eq({ writer, #foreign > 0 }, { writer, writer ~= "openai" })
  local body = read(reader, messages)

  walk(body, function(value)
    if type(value) == "string" then
      eq({ leaked = vim.tbl_contains(foreign, value) and value or nil }, {})
    end
    eq({ reasoning = is_reasoning(value) and value or nil }, {})
  end)
end

-- The openai reply carries DeepSeek's reasoning_content, which only an extension's parse_meta reads
T["the reasoning capability matches what the adapter delivers"] = MiniTest.new_set({
  parametrize = {
    { "openai", { "deepseek_streaming.txt" }, false },
    { "openai_responses", { "openai_responses_reasoning_streaming.txt" }, true },
    { "gemini", { "gemini_reasoning.txt" }, true },
    { "anthropic", { "anthropic_thinking_tool.txt", "anthropic_text.txt" }, true },
  },
})

T["the reasoning capability matches what the adapter delivers"]["on"] = function(name, replies, expected)
  local session = open(name, replies)
  local reply, err = session:prompt({ content = "go" }):wait(1000)
  eq(err, nil)
  eq(reply.reasoning ~= nil, expected)
  eq(session.adapter.capabilities.reasoning, expected)
end

T["gemini signs each call it didn't write with the placeholder"] = MiniTest.new_set({
  parametrize = { { "openai" }, { "openai_responses" }, { "anthropic" } },
})

T["gemini signs each call it didn't write with the placeholder"]["from"] = function(writer)
  local input = read("gemini", history(writer))

  local signatures = {}
  for _, step in ipairs(input) do
    if step.type == "function_call" then
      signatures[#signatures + 1] = step.signature or false
    end
  end
  eq(#signatures, #ADAPTERS[writer].calls)
  for _, signature in ipairs(signatures) do
    eq(signature, "skip_thought_signature_validator")
  end
end

return T
