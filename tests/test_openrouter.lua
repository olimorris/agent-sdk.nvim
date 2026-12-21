local sdk = require("agent_sdk")
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

---Load the OpenRouter block exactly as the docs print it, so the docs and the test can't drift apart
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
  sdk.setup({ adapters = { openrouter = config } })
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
  session:prompt("hi"):wait(1000)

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
  first:prompt("one"):wait(1000)
  first:prompt("two"):wait(1000)
  local second = make()
  second:prompt("three"):wait(1000)

  eq(#fake.calls, 3)
  eq(fake.calls[1].body.session_id, fake.calls[2].body.session_id)
  eq(fake.calls[1].body.session_id ~= fake.calls[3].body.session_id, true)
end

T["streams the reply to the session's handlers"] = function()
  local text, done = {}, 0
  local session = make({
    text = function(event)
      text[#text + 1] = event.text
    end,
    done = function()
      done = done + 1
    end,
  })
  session:prompt("hi"):wait(1000)

  eq(table.concat(text), "Dynamic, Flexible. \n\nIs there anything specific you would like to know about Ruby?")
  eq(done, 1)
end

return T
