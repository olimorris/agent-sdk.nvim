-- An `on.request` handler that raises before it answers: the SDK answers for it, so the reply carries on
local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_acp = dofile("tests/fake_acp.lua")
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local TOOL_CALL =
  '{"choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"weather","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}'
local TOOL_CALL_STREAM = 'data: {"choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"weather","arguments":"{}"}}]}}]}\n\n'
  .. 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}\n\ndata: [DONE]\n'
local DONE = '{"choices":[{"index":0,"message":{"role":"assistant","content":"Done"}}]}'
local DONE_STREAM = 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Done"}}]}\n\n'
  .. 'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n'

local ALLOW = { optionId = "yes", name = "Allow", kind = "allow_once" }
local REJECT = { optionId = "no", name = "Reject", kind = "reject_once" }

local agent, http, schedule, surfaced

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agent = fake_acp.install()
      http = fake_http.install()
      surfaced = {}
      schedule = vim.schedule
      vim.schedule = function(fn)
        schedule(function()
          local ok, err = pcall(fn)
          if not ok then
            surfaced[#surfaced + 1] = err
          end
        end)
      end
    end,
    post_case = function()
      vim.schedule = schedule
      agent.restore()
      http.restore()
    end,
  },
})

---Prompt over HTTP with a model that calls one tool, then says "Done"
---@param opts { on: table?, prompt_on: table?, stream: boolean }
local function call_tool(opts)
  agentsdk.setup({ adapters = { openai = { base = "openai", env = { api_key = "cmd:printf dummy-key" } } } })
  local replies = opts.stream and { TOOL_CALL_STREAM, DONE_STREAM } or { TOOL_CALL, DONE }
  http.on_call = function(call, number)
    fake_http.deliver(call, replies[number])
  end
  local session = sdk.session({ adapter = sdk.adapter("openai"), on = opts.on })
  local task = session:prompt({ content = "weather?", stream = opts.stream, on = opts.prompt_on })
  vim.wait(500, function()
    return #http.calls == 2
  end)
  eq(#http.calls, 2)
  local reply = task:wait(1000)
  eq(reply.text, "Done")
  local messages = http.calls[2].body.messages
  return messages[#messages].content, reply
end

---Prompt an ACP agent that makes one request, then ends its turn
---@param request { method: string, params: table }
---@param opts { on: table?, prompt_on: table?, stream: boolean? }
local function agent_request(request, opts)
  agentsdk.setup({ adapters = { agent = { base = "acp", commands = { default = { "some-agent" } } } } })
  local prompt
  agent.on_prompt = function(message)
    prompt = message
    agent.send({ id = 99, method = request.method, params = request.params })
  end
  local function answers()
    return vim.tbl_filter(function(message)
      return message.id == 99
    end, agent.sent)
  end

  local session = sdk.session({ adapter = sdk.adapter("agent"), on = opts.on })
  local task = session:prompt({ content = "hi", stream = opts.stream, on = opts.prompt_on })
  vim.wait(500, function()
    return #answers() > 0
  end)
  -- Leaves time for a second answer, which the agent must never get
  vim.wait(20)
  eq(#answers(), 1)
  agent.send({ id = prompt.id, result = { stopReason = "end_turn" } })
  local reply, err = task:wait(1000)
  eq(err, nil)
  eq(type(reply), "table")
  return answers()[1]
end

local function permission(options)
  return {
    method = "session/request_permission",
    params = { sessionId = "s1", toolCall = { toolCallId = "t1", kind = "execute" }, options = options },
  }
end

local FILES = {
  read_file = { method = "fs/read_text_file", params = { sessionId = "s1", path = "/p/a.lua" } },
  write_file = { method = "fs/write_text_file", params = { sessionId = "s1", path = "/p/a.lua", content = "x" } },
}

local function crash()
  error("boom", 0)
end

local function answer_then_crash(...)
  local answer = { ... }
  return function(data)
    data.respond(unpack(answer))
    crash()
  end
end

local function crash_then_answer(...)
  local answer = { ... }
  return function(data)
    vim.schedule(function()
      data.respond(unpack(answer))
    end)
    crash()
  end
end

---The provider or agent is told something, but not the plugin's own error
local function expect_generic(message)
  eq(type(message), "string")
  eq(message ~= "", true)
  eq(message:find("boom", 1, true), nil)
  eq(message:find("traceback", 1, true), nil)
end

T["http"] = MiniTest.new_set({ parametrize = { { true }, { false } } })

T["http"]["a tool_call handler that raises fails the call"] = function(stream)
  local content, reply = call_tool({ stream = stream, on = { request = { tool_call = crash } } })
  expect_generic(content)
  eq(reply.tool_calls[1].status, "failed")
  eq(surfaced, { "boom" })
end

T["http"]["a prompt's own tool_call handler that raises fails the call"] = function(stream)
  local content = call_tool({
    stream = stream,
    on = { request = { tool_call = answer_then_crash("session") } },
    prompt_on = { request = { tool_call = crash } },
  })
  expect_generic(content)
  eq(surfaced, { "boom" })
end

T["http"]["a result given before the handler raised stands"] = function(stream)
  local content, reply = call_tool({ stream = stream, on = { request = { tool_call = answer_then_crash("sunny") } } })
  eq(content, "sunny")
  eq(reply.tool_calls[1].status, "completed")
  eq(surfaced, { "boom" })
end

T["http"]["a late result from a handler that raised is ignored"] = function(stream)
  local content, reply = call_tool({ stream = stream, on = { request = { tool_call = crash_then_answer("late") } } })
  expect_generic(content)
  eq(reply.tool_calls[1].status, "failed")
end

T["acp"] = MiniTest.new_set({ parametrize = { { true }, { false } } })

T["acp"]["a permission handler that raises rejects the request"] = function(stream)
  local answer =
    agent_request(permission({ ALLOW, REJECT }), { stream = stream, on = { request = { permission = crash } } })
  eq(answer.result.outcome, { outcome = "selected", optionId = "no" })
  eq(surfaced, { "boom" })
end

T["acp"]["a prompt's own permission handler that raises rejects the request"] = function(stream)
  local answer = agent_request(permission({ ALLOW, REJECT }), {
    stream = stream,
    on = { request = { permission = answer_then_crash("yes") } },
    prompt_on = { request = { permission = crash } },
  })
  eq(answer.result.outcome, { outcome = "selected", optionId = "no" })
end

T["acp"]["file handlers that raise fail the request"] = function(stream)
  for kind, request in pairs(FILES) do
    agent.sent = {}
    surfaced = {}
    local answer = agent_request(request, { stream = stream, on = { request = { [kind] = crash } } })
    eq(answer.result, nil)
    expect_generic(answer.error.message)
    eq(surfaced, { "boom" })
  end
end

T["acp"]["a prompt's own file handler that raises fails the request"] = function(stream)
  local answer = agent_request(FILES.read_file, {
    stream = stream,
    on = { request = { read_file = answer_then_crash("session") } },
    prompt_on = { request = { read_file = crash } },
  })
  expect_generic(answer.error.message)
end

T["acp answers"] = MiniTest.new_set()

T["acp answers"]["a permission handler that raises cancels when the agent has no reject option"] = function()
  local answer = agent_request(permission({ ALLOW }), { on = { request = { permission = crash } } })
  eq(answer.result.outcome, { outcome = "cancelled" })
end

T["acp answers"]["an answer given before the handler raised stands"] = function()
  local allowed = agent_request(permission({ ALLOW, REJECT }), {
    on = { request = { permission = answer_then_crash("yes") } },
  })
  eq(allowed.result.outcome, { outcome = "selected", optionId = "yes" })

  agent.sent = {}
  local read = agent_request(FILES.read_file, { on = { request = { read_file = answer_then_crash("text") } } })
  eq(read.result, { content = "text" })
end

T["acp answers"]["the test adapter's file request isn't failed once it's answered"] = function()
  local answers = {}
  local function record(kind)
    return function(value)
      answers[#answers + 1] = { kind, value }
    end
  end
  local scripted = require("agentsdk.test").adapter({
    type = "acp",
    replies = {
      {
        { type = "read_file", path = "/p/a.lua", respond = record("respond"), fail = record("fail") },
        { type = "done" },
      },
    },
  })
  agentsdk.setup({ adapters = { scripted = scripted } })
  local session = sdk.session({
    adapter = sdk.adapter("scripted"),
    on = { request = { read_file = answer_then_crash("text") } },
  })
  session:prompt({ content = "hi" }):wait(1000)
  eq(answers, { { "respond", "text" } })
end

T["acp answers"]["a late answer from a handler that raised is ignored"] = function()
  local rejected = agent_request(permission({ ALLOW, REJECT }), {
    on = { request = { permission = crash_then_answer("yes") } },
  })
  eq(rejected.result.outcome, { outcome = "selected", optionId = "no" })

  agent.sent = {}
  local read = agent_request(FILES.read_file, { on = { request = { read_file = crash_then_answer("late") } } })
  expect_generic(read.error.message)
end

T["a title handler that throws leaves the reply and the session's title alone"] = function()
  agentsdk.setup({
    adapters = {
      scripted = require("agentsdk.test").adapter({
        type = "acp",
        replies = { { { type = "title", title = "Fix auth" }, { type = "text", text = "Hi" }, { type = "done" } } },
      }),
    },
  })
  local session = sdk.session({
    adapter = sdk.adapter("scripted"),
    on = {
      title = function()
        error("broken handler")
      end,
    },
  })
  local reply = session:prompt({ content = "hi" }):wait(1000)
  eq({ reply.text, session.title }, { "Hi", "Fix auth" })
  vim.wait(20)
  eq({ #surfaced, surfaced[1]:find("broken handler", 1, true) ~= nil }, { 1, true })
end

return T
