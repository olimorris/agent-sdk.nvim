-- The cached token counts in usage, which every HTTP adapter reports under the names ACP agents use
local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

---How each API format reports a request, with the counts in the provider's own fields
local FORMATS = {
  anthropic = {
    whole = function(usage)
      return { type = "message", role = "assistant", content = { { type = "text", text = "ok" } }, usage = usage }
    end,
    stream = function(usage)
      return {
        { type = "message_start", message = { role = "assistant", usage = usage } },
        { type = "message_delta", delta = { stop_reason = "end_turn" }, usage = { output_tokens = 2 } },
      }
    end,
    plain = { input_tokens = 10, output_tokens = 2 },
    cached = {
      input_tokens = 10,
      output_tokens = 2,
      cache_read_input_tokens = 900,
      cache_creation_input_tokens = 20,
    },
  },
  openai = {
    whole = function(usage)
      return { choices = { { index = 0, message = { role = "assistant", content = "ok" } } }, usage = usage }
    end,
    stream = function(usage)
      return { { choices = {}, usage = usage } }
    end,
    plain = { prompt_tokens = 1000, completion_tokens = 2, total_tokens = 1002 },
    cached = {
      prompt_tokens = 1000,
      completion_tokens = 2,
      total_tokens = 1002,
      prompt_tokens_details = { cached_tokens = 900, cache_write_tokens = 20 },
    },
  },
  openai_responses = {
    whole = function(usage)
      return { object = "response", status = "completed", output = {}, usage = usage }
    end,
    stream = function(usage)
      return { { type = "response.completed", response = { object = "response", output = {}, usage = usage } } }
    end,
    plain = { input_tokens = 1000, output_tokens = 2, total_tokens = 1002 },
    cached = {
      input_tokens = 1000,
      output_tokens = 2,
      total_tokens = 1002,
      input_tokens_details = { cached_tokens = 900, cache_write_tokens = 20 },
    },
  },
  gemini = {
    whole = function(usage)
      return { status = "completed", steps = {}, usage = usage }
    end,
    stream = function(usage)
      return { { event_type = "interaction.completed", interaction = { status = "completed", usage = usage } } }
    end,
    plain = { total_input_tokens = 1000, total_tokens = 1002 },
    cached = { total_input_tokens = 1000, total_tokens = 1002, total_cached_tokens = 900 },
  },
}

local function sse(events)
  return table.concat(
    vim.tbl_map(function(event)
      return "data: " .. vim.json.encode(event)
    end, events),
    "\n"
  )
end

local function make(adapter, replies, on)
  adapter = vim.tbl_deep_extend("force", { env = { api_key = "cmd:printf dummy-key" } }, adapter)
  agentsdk.setup({ adapters = { mine = adapter } })
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number])
  end
  return sdk.session({ adapter = sdk.adapter("mine"), on = on })
end

---The usage of a prompt whose one request reports the given counts
local function usage_for(name, counts, stream)
  local format = FORMATS[name]
  local text = stream and sse(format.stream(counts)) or vim.json.encode(format.whole(counts))
  local reply, err = make({ base = name }, { text }):prompt({ content = "hi", stream = stream }):wait(1000)
  eq(err, nil)
  return reply.usage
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

T["each API format"] = MiniTest.new_set({
  parametrize = {
    { "anthropic", true },
    { "anthropic", false },
    { "openai", true },
    { "openai", false },
    { "openai_responses", true },
    { "openai_responses", false },
    { "gemini", true },
    { "gemini", false },
  },
})

T["each API format"]["reports the cached tokens the provider sent"] = function(name, stream)
  local usage = usage_for(name, FORMATS[name].cached, stream)
  eq(usage.cache_read_input_tokens, 900)
  -- Gemini has no count for cache writes
  eq(usage.cache_creation_input_tokens, name ~= "gemini" and 20 or nil)
  eq(usage.output_tokens, 2)
end

-- Anthropic's own count leaves the cached tokens out: 10 fresh, 900 read and 20 written. The rest report the whole 1000
T["each API format"]["input_tokens is everything sent, cached or not"] = function(name, stream)
  local usage = usage_for(name, FORMATS[name].cached, stream)
  eq(usage.input_tokens, name == "anthropic" and 930 or 1000)
end

T["each API format"]["leaves out the counts the provider didn't send"] = function(name, stream)
  local usage = usage_for(name, FORMATS[name].plain, stream)
  eq(usage.cache_read_input_tokens, nil)
  eq(usage.cache_creation_input_tokens, nil)
end

T["anthropic: null counts are left out"] = MiniTest.new_set({ parametrize = { { true }, { false } } })

T["anthropic: null counts are left out"]["when streaming or not"] = function(stream)
  local counts = {
    input_tokens = 10,
    output_tokens = 2,
    cache_read_input_tokens = vim.NIL,
    cache_creation_input_tokens = vim.NIL,
  }
  eq(usage_for("anthropic", counts, stream), { input_tokens = 10, output_tokens = 2 })
end

T["anthropic: the running totals in message_delta replace message_start's"] = function()
  local text = sse({
    { type = "message_start", message = { usage = FORMATS.anthropic.cached } },
    { type = "message_delta", delta = {}, usage = { output_tokens = 2, cache_read_input_tokens = 1500 } },
  })
  local reply = make({ base = "anthropic" }, { text }):prompt({ content = "hi" }):wait(1000)
  eq(reply.usage, {
    input_tokens = 1530,
    output_tokens = 2,
    cache_read_input_tokens = 1500,
    cache_creation_input_tokens = 20,
  })
end

T["counts add up across a tool call's requests and don't leak into the next"] = function()
  local function reply(usage, message)
    return vim.json.encode({ choices = { { index = 0, message = message } }, usage = usage })
  end
  local call = { id = "a", type = "function", ["function"] = { name = "ls", arguments = "{}" } }
  local plain = FORMATS.openai.plain
  local seen = {}
  local session = make({ base = "openai" }, {
    reply(FORMATS.openai.cached, { role = "assistant", tool_calls = { call } }),
    reply(vim.tbl_extend("force", plain, { prompt_tokens_details = { cached_tokens = 50 } }), { content = "ok" }),
    reply(plain, { content = "ok" }),
  }, {
    usage = function(data)
      seen[#seen + 1] = { data.cache_read_input_tokens or "none", data.cache_creation_input_tokens or "none" }
    end,
    request = {
      tool_call = function(data)
        data.respond("a.lua")
      end,
    },
  })

  local first = session:prompt({ content = "hi", stream = false }):wait(1000)
  eq(first.usage.cache_read_input_tokens, 950)
  eq(first.usage.cache_creation_input_tokens, 20)

  local second = session:prompt({ content = "again", stream = false }):wait(1000)
  eq(second.usage, { input_tokens = 1000, output_tokens = 2 })
  eq(seen, { { 900, 20 }, { 50, "none" }, { "none", "none" } })
end

T["an extension's own parse_tokens still only has to return the total"] = function()
  local text = sse(FORMATS.openai.stream(FORMATS.openai.cached))
  local reply = make({
      base = "openai",
      handlers = {
        response = {
          parse_tokens = function(self)
            self.temp.input_tokens = 7
            return 10
          end,
        },
      },
    }, { text })
    :prompt({ content = "hi" })
    :wait(1000)
  eq(reply.usage, { input_tokens = 7, output_tokens = 3 })
end

return T
