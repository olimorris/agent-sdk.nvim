local parameters = require("agentsdk.adapters.parameters")

local eq = MiniTest.expect.equality

local TARGETS = { "acp", "anthropic", "gemini", "openai", "openai_responses" }
local REASONS = { opts = { can_reason = true } }

local T = MiniTest.new_set()

T["every mapping covers every shared parameter with a link to the vendor's docs"] = function()
  for _, target in ipairs(TARGETS) do
    local mapping = parameters.mapping(target)
    for _, key in ipairs(parameters.SHARED) do
      local entry = mapping[key]
      eq({ target, key, type(entry) }, { target, key, "table" })
      eq({ target, key, vim.startswith(entry.ref or "", "https://") }, { target, key, true })
    end
  end
end

T["the reference docs show each mapping's field"] = function()
  local docs = table.concat(vim.fn.readfile("doc/configure/parameters.mdx"), "\n")
  for _, key in ipairs(parameters.SHARED) do
    local row = docs:match("\n| `" .. key .. "` |([^\n]*)")
    MiniTest.expect.no_equality(row, nil)
    for _, target in ipairs({ "anthropic", "gemini", "openai", "openai_responses" }) do
      local to = parameters.mapping(target)[key].to
      local shown = to and ("`" .. to .. "`") or "Ignored"
      eq({ key, target, row:find(shown, 1, true) ~= nil }, { key, target, true })
    end
  end
end

T["acp"] = MiniTest.new_set()

T["acp"]["passes every parameter through as a category, default included"] = function()
  eq(
    parameters.translate({
      params = { mode = "plan", model = "opus", model_config = "fast", thought_level = "default" },
      target = "acp",
    }),
    { mode = "plan", model = "opus", model_config = "fast", thought_level = "default" }
  )
end

T["anthropic"] = MiniTest.new_set()

T["anthropic"]["thought_level becomes output_config.effort, beside the user's own output_config"] = function()
  eq(
    parameters.translate({
      model = REASONS,
      params = { model = "m", output_config = { format = { type = "json_schema" } }, thought_level = "max" },
      target = "anthropic",
    }),
    { model = "m", output_config = { effort = "max", format = { type = "json_schema" } } }
  )
end

T["anthropic"]["mode is dropped and other keys pass through"] = function()
  eq(
    parameters.translate({ model = REASONS, params = { mode = "plan", top_p = 0.9 }, target = "anthropic" }),
    { top_p = 0.9 }
  )
end

T["anthropic"]["default sends nothing"] = function()
  eq(parameters.translate({ model = REASONS, params = { thought_level = "default" }, target = "anthropic" }), {})
end

T["anthropic"]["a model that can't reason gets no effort, even one set as output_config.effort"] = function()
  eq(parameters.translate({ params = { thought_level = "high" }, target = "anthropic" }), {})
  eq(
    parameters.translate({ params = { output_config = { effort = "high", format = {} } }, target = "anthropic" }),
    { output_config = { format = {} } }
  )
end

T["gemini"] = MiniTest.new_set()

T["gemini"]["thought_level becomes generation_config.thinking_level, beside the user's own settings"] = function()
  eq(
    parameters.translate({
      model = REASONS,
      params = { mode = "plan", model = "m", generation_config = { temperature = 1 }, thought_level = "low" },
      target = "gemini",
    }),
    { model = "m", generation_config = { temperature = 1, thinking_level = "low" } }
  )
end

T["gemini"]["default sends nothing"] = function()
  eq(parameters.translate({ model = REASONS, params = { thought_level = "default" }, target = "gemini" }), {})
end

T["gemini"]["a model that can't reason gets no thinking level"] = function()
  eq(
    parameters.translate({
      params = { thought_level = "high", generation_config = { thinking_level = "high" } },
      target = "gemini",
    }),
    {
      generation_config = {},
    }
  )
end

T["openai"] = MiniTest.new_set()

T["openai"]["thought_level becomes reasoning_effort"] = function()
  eq(
    parameters.translate({ model = REASONS, params = { model = "gpt-5", thought_level = "low" }, target = "openai" }),
    {
      model = "gpt-5",
      reasoning_effort = "low",
    }
  )
end

T["openai"]["a model that can't reason gets no reasoning_effort, even one the user set directly"] = function()
  eq(
    parameters.translate({
      model = { opts = {} },
      params = { reasoning_effort = "high", temperature = 0 },
      target = "openai",
    }),
    { temperature = 0 }
  )
end

T["openai_responses"] = MiniTest.new_set()

T["openai_responses"]["thought_level becomes reasoning.effort, beside the user's own reasoning"] = function()
  eq(
    parameters.translate({
      model = REASONS,
      params = { model = "gpt-5", reasoning = { summary = "detailed" }, thought_level = "low" },
      target = "openai_responses",
    }),
    { model = "gpt-5", reasoning = { effort = "low", summary = "detailed" } }
  )
end

T["openai_responses"]["mode is dropped and default sends nothing"] = function()
  eq(
    parameters.translate({
      model = REASONS,
      params = { mode = "plan", thought_level = "default" },
      target = "openai_responses",
    }),
    {}
  )
end

T["openai_responses"]["a model that can't reason gets no effort, even one set as reasoning.effort"] = function()
  eq(parameters.translate({ params = { thought_level = "high" }, target = "openai_responses" }), {})
  eq(
    parameters.translate({
      model = { opts = {} },
      params = { reasoning = { effort = "high", summary = "auto" } },
      target = "openai_responses",
    }),
    { reasoning = { summary = "auto" } }
  )
end

T["translate leaves the caller's table untouched"] = function()
  local params = { mode = "plan", thought_level = "high" }
  parameters.translate({ model = REASONS, params = params, target = "openai" })
  eq(params, { mode = "plan", thought_level = "high" })
end

return T
