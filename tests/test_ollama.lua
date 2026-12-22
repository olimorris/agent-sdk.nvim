local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake
local saved_key

---Load the Ollama block exactly as the docs print it
---@return table
local function documented_config()
  local doc = fake_http.read("doc/configure/providers.mdx")
  local section = assert(doc:match("\n## Ollama\n(.-)\n## "), "providers.mdx has no Ollama section")
  local block = assert(section:match("```lua\n(.-)```"), "the Ollama section has no lua block")
  local chunk = assert(load("return {\n" .. block .. "\n}", "providers.mdx"))
  return assert(chunk().ollama, "the block doesn't define ollama")
end

local function make(opts)
  opts = opts or {}
  local config = vim.tbl_deep_extend("force", documented_config(), opts.overrides or {})
  agentsdk.setup({ adapters = { ollama = config } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, (opts.replies or {})[number] or fake_http.read("tests/stubs/openai_streaming.txt"))
  end
  return sdk.session({ adapter = sdk.adapter("ollama"), on = opts.on, tools = opts.tools })
end

local function settle()
  vim.wait(1000, function()
    return #fake.gets >= 1
  end)
  vim.wait(50)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fake = fake_http.install()
      saved_key = vim.env.OPENAI_API_KEY
    end,
    post_case = function()
      fake.restore()
      vim.env.OPENAI_API_KEY = saved_key
    end,
  },
})

T["sends the chat request to local Ollama with the configured model"] = function()
  make():prompt({ content = "hi" }):wait(1000)

  local call = fake.calls[1]
  eq(call.opts.url, "http://localhost:11434/v1/chat/completions")
  eq(call.body.model, documented_config().parameters.model)
end

T["a url override sends the request to the other host"] = function()
  make({ overrides = { url = "http://gpu-box:11434/v1/chat/completions" } }):prompt({ content = "hi" }):wait(1000)

  eq(fake.calls[1].opts.url, "http://gpu-box:11434/v1/chat/completions")
end

T["doesn't send the user's OPENAI_API_KEY to Ollama"] = function()
  vim.env.OPENAI_API_KEY = "sk-real-openai-secret"
  fake.on_get = function(call)
    fake_http.deliver(call, '{"data":[{"id":"llama3.2"}]}')
  end
  make():prompt({ content = "hi" }):wait(1000)
  settle()

  eq(fake.calls[1].headers_text:find("sk-real-openai-secret", 1, true), nil)
  eq(fake.gets[1].headers_text:find("sk-real-openai-secret", 1, true), nil)
end

T["the prompt succeeds with no key set anywhere"] = function()
  vim.env.OPENAI_API_KEY = nil
  local reply, err = make():prompt({ content = "hi" }):wait(1000)

  eq(err, nil)
  eq(reply.text, "Dynamic, Flexible. \n\nIs there anything specific you would like to know about Ruby?")
end

T["lists Ollama's installed models and never openai's"] = function()
  fake.on_get = function(call)
    fake_http.deliver(call, '{"object":"list","data":[{"id":"qwen3:8b"},{"id":"llama3.2:latest"}]}')
  end
  local session = make()
  local gpt = vim.tbl_keys(require("agentsdk.adapters.http.openai").models)
  local function no_gpt()
    for _, id in ipairs(session.adapter.capabilities.models) do
      eq(vim.tbl_contains(gpt, id), false)
    end
  end
  no_gpt()

  session:prompt({ content = "hi" }):wait(1000)
  settle()

  eq(fake.gets[1].opts.url, "http://localhost:11434/v1/models")
  eq(session.adapter.capabilities.models, { "llama3.2:latest", "qwen3:8b" })
  no_gpt()
end

T["streamed tool calls come through and are answered"] = function()
  local calls = {}
  local on = {
    request = {
      tool_call = function(call)
        calls[#calls + 1] = { call.id, call.name, call.arguments }
        call.respond("sunny")
      end,
    },
  }
  local done = '{"choices":[{"index":0,"message":{"role":"assistant","content":"Done"}}]}'
  local session = make({ on = on, replies = { fake_http.read("tests/stubs/openai_tools_streaming.txt"), done } })
  local reply = session:prompt({ content = "weather?" }):wait(1000)

  eq(calls, {
    { "call_RJU6xfk0OzQF3Gg9cOFS5RY7", "weather", { location = "London", units = "celsius" } },
    { "call_a9oyUMlFhnX8HvqzlfIx5Uek", "weather", { location = "Paris", units = "celsius" } },
  })
  eq(reply.text, "Done")
  local sent = fake.calls[2].body.messages
  eq(sent[3], { role = "tool", content = "sunny", tool_call_id = "call_RJU6xfk0OzQF3Gg9cOFS5RY7" })
  eq(fake.calls[2].opts.url, "http://localhost:11434/v1/chat/completions")
end

return T
