local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

---Load the OpenRouter block exactly as the docs print it
---@return table
local function documented_config()
  local doc = fake_http.read("doc/configure/providers.mdx")
  local section = assert(doc:match("\n## OpenRouter\n(.-)\n## "), "providers.mdx has no OpenRouter section")
  local block = assert(section:match("```lua\n(.-)```"), "the OpenRouter section has no lua block")
  local chunk = assert(load("return {\n" .. block .. "\n}", "providers.mdx"))
  return assert(chunk().openrouter, "the block doesn't define openrouter")
end

local function make(on)
  local config = documented_config()
  config.env = { api_key = "cmd:printf dummy-key" }
  agentsdk.setup({ adapters = { openrouter = config } })
  fake.on_call = function(call)
    fake_http.deliver(call, fake_http.read("tests/stubs/openai_streaming.txt"))
  end
  return sdk.session({ adapter = sdk.adapter("openrouter"), on = on })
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

T["sends the documented request to OpenRouter"] = function()
  local session = make()
  session:prompt({ content = "hi" }):wait(1000)

  local call = fake.calls[1]
  eq(call.opts.url, "https://openrouter.ai/api/v1/chat/completions")
  eq(call.headers_text:find("Bearer dummy-key", 1, true) ~= nil, true)
  eq(call.body.model, "openai/gpt-5.4-mini")
  eq(call.body.models, { "anthropic/claude-sonnet-5", "google/gemini-3.5-flash" })
  eq(call.body.provider, { sort = "throughput", allow_fallbacks = true })
  eq(type(call.body.session_id), "string")
  eq(call.body.session_id ~= "", true)
end

T["keeps one session_id per session"] = function()
  local first = make()
  first:prompt({ content = "one" }):wait(1000)
  first:prompt({ content = "two" }):wait(1000)
  local second = make()
  second:prompt({ content = "three" }):wait(1000)

  eq(#fake.calls, 3)
  eq(fake.calls[1].body.session_id, fake.calls[2].body.session_id)
  eq(fake.calls[1].body.session_id ~= fake.calls[3].body.session_id, true)
end

return T
