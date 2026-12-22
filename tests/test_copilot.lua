local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")
local models = require("agentsdk.extensions.copilot.models")
local token = require("agentsdk.extensions.copilot.token")

local eq = MiniTest.expect.equality
local has = function(text, part)
  MiniTest.expect.no_equality(text:find(part, 1, true), nil)
end
local lacks = function(text, part)
  eq(text:find(part, 1, true), nil)
end

local API = "https://api.copilot.test"

local fake, config_dir, saved_env

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local function write_hosts(dir)
  vim.fn.mkdir(vim.fs.joinpath(dir, "github-copilot"), "p")
  local file = assert(io.open(vim.fs.joinpath(dir, "github-copilot", "hosts.json"), "w"))
  file:write('{"github.com:Iv1.b507a08c87ecfe98":{"user":"someone","oauth_token":"gho_oauth"}}')
  file:close()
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

local function kinds(log)
  return vim.tbl_map(function(entry)
    return entry[1]
  end, log)
end

---Answer GETs to the token and models URLs, as GitHub and Copilot would
local function serve()
  fake.on_get = function(call)
    if call.opts.url == token.TOKEN_URL then
      fake_http.deliver(
        call,
        vim.json.encode({ token = "tid=copilot-token", expires_at = os.time() + 1800, endpoints = { api = API } })
      )
    elseif call.opts.url == API .. "/models" then
      fake_http.deliver(call, stub("copilot_models.json"))
    else
      fake_http.fail(call, "unexpected GET " .. call.opts.url)
    end
  end
end

local function gets_to(url)
  return vim.tbl_filter(function(call)
    return call.opts.url == url
  end, fake.gets)
end

local function make(replies, opts)
  opts = opts or {}
  agentsdk.setup({ adapters = { copilot = opts.adapter or require("agentsdk.extensions.copilot") } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number], opts.status)
  end
  return sdk.session({
    adapter = sdk.adapter("copilot"),
    model = opts.model,
    on = opts.on,
    tools = opts.tools,
  })
end

local done = 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Done"}}],"created":1}'

local WEATHER = {
  name = "weather",
  description = "Get the weather",
  parameters = { type = "object", properties = { location = { type = "string" } }, required = { "location" } },
}

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fake = fake_http.install()
      token.clear()
      models.clear()
      saved_env = { XDG_CONFIG_HOME = vim.env.XDG_CONFIG_HOME, CODESPACES = vim.env.CODESPACES }
      vim.env.CODESPACES = nil
      config_dir = vim.fn.tempname()
      vim.fn.mkdir(config_dir, "p")
      vim.env.XDG_CONFIG_HOME = config_dir
      write_hosts(config_dir)
      serve()
    end,
    post_case = function()
      fake.restore()
      vim.env.XDG_CONFIG_HOME = saved_env.XDG_CONFIG_HOME
      vim.env.CODESPACES = saved_env.CODESPACES
      vim.fn.delete(config_dir, "rf")
      token.clear()
      models.clear()
    end,
  },
})

T["streams text, usage and done through Chat Completions with Copilot's auth"] = function()
  local log, on = recorder()
  local session = make({ stub("copilot_streaming.txt") }, { on = on })
  local reply, err = session:prompt({ content = "hi" }):wait(1000)

  eq(err, nil)
  eq(reply.text, "Hello from Copilot")
  eq(reply.usage, { input_tokens = 20, output_tokens = 4, cache_read_input_tokens = 0 })
  eq(kinds(log), { "text", "text", "usage", "done" })

  local exchanges = gets_to(token.TOKEN_URL)
  eq(#exchanges, 1)
  has(exchanges[1].headers_text, "Authorization: Bearer gho_oauth")

  local call = fake.calls[1]
  eq(call.opts.url, API .. "/chat/completions")
  has(call.headers_text, "Authorization: Bearer tid=copilot-token")
  has(call.headers_text, "Copilot-Integration-Id: vscode-chat")
  local v = vim.version()
  has(call.headers_text, ("Editor-Version: Neovim/%d.%d.%d"):format(v.major, v.minor, v.patch))
  lacks(call.headers_text, "X-Initiator")
end

T["the models request carries the API version and the Copilot token"] = function()
  make({ stub("copilot_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  local call = gets_to(API .. "/models")[1]
  has(call.headers_text, "X-Github-Api-Version: 2025-10-01")
  has(call.headers_text, "Authorization: Bearer tid=copilot-token")
end

T["the token is reused until it expires, then exchanged again"] = function()
  local session = make({ stub("copilot_streaming.txt"), stub("copilot_streaming.txt"), stub("copilot_streaming.txt") })
  session:prompt({ content = "one" }):wait(1000)
  vim.wait(50)
  session:prompt({ content = "two" }):wait(1000)
  vim.wait(50)
  eq(#gets_to(token.TOKEN_URL), 1)

  token.cache.token.expires_at = os.time() - 1
  session:prompt({ content = "three" }):wait(1000)
  eq(#gets_to(token.TOKEN_URL), 2)
  eq(#fake.calls, 3)
end

T["the first prompt lists Copilot's chat models, with auto"] = function()
  local session = make({ stub("copilot_streaming.txt") })
  eq(session.adapter.capabilities.models, { "auto" })
  session:prompt({ content = "hi" }):wait(1000)
  vim.wait(1000, function()
    return #session.adapter.capabilities.models > 1
  end)
  eq(session.adapter.capabilities.models, { "auto", "gemini-3-pro", "gpt-4.1", "gpt-5-codex", "o1-mini" })
end

T["a model on the responses endpoint goes through the openai_responses handlers"] = function()
  local log, on = recorder()
  local session = make({ stub("openai_responses_streaming.txt") }, { on = on, model = "gpt-5-codex" })
  local reply, err = session:prompt({ content = "hi" }):wait(1000)

  eq(err, nil)
  eq(fake.calls[1].opts.url, API .. "/responses")
  local body = fake.calls[1].body
  eq(body.model, "gpt-5-codex")
  eq(body.messages, nil)
  eq(body.input, { { role = "user", content = "hi" } })
  eq(body.store, false)
  eq(reply.text, "Dynamic, Flexible. \n\nAnything else about Ruby?")
  eq(count(log, "text") > 0, true)
  eq(count(log, "usage"), 1)
  eq(count(log, "done"), 1)
  eq(log[#log][1], "done")
end

T["auto leaves the model out of the body, a named model sends it"] = function()
  make({ stub("copilot_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.model, nil)
  eq(fake.calls[1].body.stream, true)

  -- The fake numbers calls across both sessions
  make({ "", stub("copilot_streaming.txt") }, { model = "gpt-4.1" }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[2].body.model, "gpt-4.1")
end

T["a config extending the extension picks its model with parameters"] = function()
  local adapter = { base = require("agentsdk.extensions.copilot"), parameters = { model = "gpt-4.1" } }
  make({ stub("copilot_streaming.txt") }, { adapter = adapter }):prompt({ content = "hi" }):wait(1000)
  eq(fake.calls[1].body.model, "gpt-4.1")
  has(fake.calls[1].headers_text, "Authorization: Bearer tid=copilot-token")
end

T["an env set on a config extending the extension never runs, as Copilot needs no API key"] = function()
  local ran = vim.fn.tempname()
  local adapter = {
    base = require("agentsdk.extensions.copilot"),
    env = { api_key = ("cmd:echo x >> %s; printf key"):format(ran) },
  }
  local session = make({ stub("copilot_streaming.txt") }, { adapter = adapter })
  local _, err = session:prompt({ content = "hi" }):wait(1000)
  vim.wait(1000, function()
    return #session.adapter.capabilities.models > 1
  end)

  eq(err, nil)
  eq(#session.adapter.capabilities.models > 1, true)
  eq(vim.fn.filereadable(ran), 0)
end

T["tool calls round trip, and the follow-up is marked as the agent's"] = function()
  local log, on = recorder()
  local session = make({ stub("openai_tools_streaming.txt"), done }, { on = on, tools = { WEATHER } })
  local reply = session:prompt({ content = "weather?" }):wait(1000)

  eq(count(log, "tool_call"), 2)
  eq(reply.text, "Done")
  eq(#fake.calls, 2)
  eq(fake.calls[1].body.tools[1]["function"].name, "weather")
  lacks(fake.calls[1].headers_text, "X-Initiator")
  has(fake.calls[2].headers_text, "X-Initiator: agent")

  local messages = fake.calls[2].body.messages
  eq(messages[2].role, "assistant")
  eq(#messages[2].tool_calls, 2)
  eq(messages[3].role, "tool")
  eq(messages[3].content, "sunny")
  eq(messages[3].tool_call_id, "call_RJU6xfk0OzQF3Gg9cOFS5RY7")
end

T["a model that can't use tools gets no tools"] = function()
  make({ stub("copilot_streaming.txt") }, { model = "o1-mini", tools = { WEATHER } })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(fake.calls[1].body.tools, nil)
end

T["at most 4 messages carry copilot_cache_control, the largest ones"] = function()
  local session = make({
    stub("copilot_streaming.txt"),
    stub("copilot_streaming.txt"),
    stub("copilot_streaming.txt"),
  })
  session:prompt({ content = "one" }):wait(1000)
  session:prompt({ content = "a much longer second question" }):wait(1000)
  session:prompt({ content = "three" }):wait(1000)

  local messages = fake.calls[3].body.messages
  eq(#messages, 5)
  local cached = {}
  for _, m in ipairs(messages) do
    if m.copilot_cache_control then
      eq(m.copilot_cache_control, { type = "ephemeral" })
      cached[#cached + 1] = m.content
    end
  end
  eq(#cached, 4)
  eq(vim.tbl_contains(cached, "one"), false)
end

T["Gemini's reasoning text and opaque data go back on the assistant message"] = function()
  local log, on = recorder()
  local session = make(
    { stub("copilot_gemini_reasoning.txt"), stub("copilot_streaming.txt") },
    { on = on, model = "gemini-3-pro" }
  )
  local reply = session:prompt({ content = "what is it?" }):wait(1000)
  eq(reply.text, "Forty-two")
  eq(reply.reasoning, "Thinking about the answer")
  eq(count(log, "reasoning"), 2)

  session:prompt({ content = "and again?" }):wait(1000)
  local assistant = fake.calls[2].body.messages[2]
  eq(assistant.role, "assistant")
  eq(assistant.content, "Forty-two")
  eq(assistant.reasoning_text, "Thinking about the answer")
  eq(assistant.reasoning_opaque, "opaque-signature-123")
  eq(assistant.reasoning, nil)
end

T["the reasoning capability is on, as Copilot delivers Gemini's reasoning"] = function()
  local session = make({ stub("copilot_gemini_reasoning.txt") }, { model = "gemini-3-pro" })
  local reply = session:prompt({ content = "what is it?" }):wait(1000)
  eq(reply.reasoning, "Thinking about the answer")
  eq(session.adapter.capabilities.reasoning, true)
end

T["a tool_calls-only assistant message is merged into the one before it"] = function()
  local session = make({ stub("copilot_streaming.txt") }, { model = "gpt-4.1" })
  local call = { id = "c1", type = "function", ["function"] = { name = "weather", arguments = "{}" } }
  session:set_messages({
    { role = "user", content = "hi" },
    { role = "llm", content = "Let me check" },
    { role = "llm", content = "", tools = { calls = { call } } },
    { role = "tool", content = "sunny", tools = { call_id = "c1" } },
  })
  session:prompt({ content = "thanks" }):wait(1000)

  local messages = fake.calls[1].body.messages
  eq(#messages, 4)
  eq(messages[2].content, "Let me check")
  eq(messages[2].tool_calls[1].id, "c1")
  eq(messages[3].tool_call_id, "c1")
end

T["an image marks the request as the user's vision request"] = function()
  make({ stub("copilot_streaming.txt") })
    :prompt({
      content = { { type = "text", text = "what's this?" }, { type = "image", data = "abc", mime_type = "image/png" } },
    })
    :wait(1000)
  has(fake.calls[1].headers_text, "X-Initiator: user")
  has(fake.calls[1].headers_text, "Copilot-Vision-Request: true")
end

T["an exceeded quota ends the prompt in one error"] = function()
  local log, on = recorder()
  local reply, err = make({ stub("copilot_quota.txt") }, { on = on, status = 402 })
    :prompt({ content = "hi" })
    :wait(1000)
  vim.wait(50)

  eq(reply, nil)
  eq(err.message, "Your Copilot quota has been exceeded for this conversation")
  eq(count(log, "error"), 1)
end

T["an exceeded quota sent as a JSON error ends the prompt in one error"] = function()
  local log, on = recorder()
  local body = '{"error":{"message":"You have exceeded your quota","code":"quota_exceeded"}}'
  local _, err = make({ body }, { on = on, status = 429 }):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(err.message, "Your Copilot quota has been exceeded for this conversation")
  eq(count(log, "error"), 1)
end

T["a streamed reply that mentions an exceeded quota isn't an error"] = function()
  local log, on = recorder()
  local text =
    'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"The quota was exceeded"}}],"created":1}'
  local reply = make({ text }, { on = on }):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(reply.text, "The quota was exceeded")
  eq(count(log, "error"), 0)
end

T["usage comes from copilot_usage when it's there"] = function()
  local text = table.concat({
    'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Hi"}}],"created":1}',
    'data: {"choices":[],"created":1,"copilot_usage":{"token_details":[{"token_type":"input","token_count":30},{"token_type":"output","token_count":5}]}}',
  }, "\n")
  local reply = make({ text }):prompt({ content = "hi" }):wait(1000)
  eq(reply.usage, { input_tokens = 30, output_tokens = 5 })
end

T["cached tokens come from copilot_usage, and from the base adapter's usage without it"] = function()
  local sidecar = {
    token_details = {
      { token_type = "input", token_count = 30 },
      { token_type = "cache_read", token_count = 900 },
      { token_type = "cache_write", token_count = 20 },
      { token_type = "output", token_count = 5 },
    },
  }
  local reply = make({ "data: " .. vim.json.encode({ choices = {}, copilot_usage = sidecar }) })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(
    reply.usage,
    { input_tokens = 950, output_tokens = 5, cache_read_input_tokens = 900, cache_creation_input_tokens = 20 }
  )

  local usage = { prompt_tokens = 20, total_tokens = 24, prompt_tokens_details = { cached_tokens = 12 } }
  fake.calls = {}
  reply = make({ "data: " .. vim.json.encode({ choices = {}, usage = usage }) }):prompt({ content = "hi" }):wait(1000)
  eq(reply.usage, { input_tokens = 20, output_tokens = 4, cache_read_input_tokens = 12 })
end

T["cached tokens in usage survive a copilot_usage that leaves them out"] = function()
  local text = "data: "
    .. vim.json.encode({
      choices = {},
      usage = { prompt_tokens = 30, total_tokens = 35, prompt_tokens_details = { cached_tokens = 12 } },
      copilot_usage = {
        token_details = { { token_type = "input", token_count = 30 }, { token_type = "output", token_count = 5 } },
      },
    })
  local reply = make({ text }):prompt({ content = "hi" }):wait(1000)
  eq(reply.usage, { input_tokens = 30, output_tokens = 5, cache_read_input_tokens = 12 })
end

T["with no GitHub token the prompt ends in one error"] = function()
  vim.fn.delete(vim.fs.joinpath(config_dir, "github-copilot"), "rf")
  local log, on = recorder()
  local reply, err = make({ stub("copilot_streaming.txt") }, { on = on }):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(reply, nil)
  has(err.message, "No GitHub Copilot token was found")
  has(err.message, "copilot.vim")
  has(err.message, "copilot.lua")
  eq(count(log, "error"), 1)
  eq(#fake.calls, 0)
  eq(#gets_to(token.TOKEN_URL), 0)
end

T["in a Codespace, GITHUB_TOKEN is the OAuth token"] = function()
  vim.fn.delete(vim.fs.joinpath(config_dir, "github-copilot"), "rf")
  local saved = vim.env.GITHUB_TOKEN
  vim.env.GITHUB_TOKEN = "ghu_codespace"
  vim.env.CODESPACES = "true"
  local ok, err = pcall(function()
    make({ stub("copilot_streaming.txt") }):prompt({ content = "hi" }):wait(1000)
  end)
  vim.env.GITHUB_TOKEN = saved
  eq(ok, true, err)
  has(gets_to(token.TOKEN_URL)[1].headers_text, "Authorization: Bearer ghu_codespace")
  eq(#fake.calls, 1)
end

T["after a 401 the next prompt exchanges a new token"] = function()
  local session = make({})
  fake.on_call = function(call, number)
    if number == 1 then
      fake_http.deliver(call, '{"error":{"message":"unauthorized"}}', 401)
    else
      fake_http.deliver(call, stub("copilot_streaming.txt"))
    end
  end
  session:prompt({ content = "hi" }):wait(1000)
  vim.wait(50)
  eq(#gets_to(token.TOKEN_URL), 1)

  local reply = session:prompt({ content = "again" }):wait(1000)
  eq(#gets_to(token.TOKEN_URL), 2)
  eq(reply.text, "Hello from Copilot")
end

return T
