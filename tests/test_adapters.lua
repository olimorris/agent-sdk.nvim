local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local test = require("agentsdk.test")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agentsdk.setup({ adapters = {} })
    end,
  },
})

T["returns nil and an error for an unknown name"] = function()
  local adapter, err = sdk.adapter("claude")
  eq(adapter, nil)
  eq(err, 'AgentSDK: no adapter named "claude". Add it to require("agentsdk").setup({ adapters = ... })')
end

local NO_SETUP = MiniTest.new_set({
  parametrize = { { "anthropic" }, { "copilot" }, { "gemini" }, { "openai" }, { "openai_responses" } },
})
T["with no setup"] = NO_SETUP

---The config that uses one of the SDK's adapters unchanged
local function unchanged(name)
  return name == "copilot" and require("agentsdk.extensions.copilot") or name
end

NO_SETUP["resolves the same adapter as configuring it unchanged"] = function(name)
  local adapter = assert(sdk.adapter(name))
  eq({ adapter.name, adapter.type }, { name, "http" })

  agentsdk.setup({ adapters = { [name] = unchanged(name) } })
  local expected = assert(sdk.adapter(name))
  eq(adapter.capabilities, expected.capabilities)
  eq(adapter, expected)
end

NO_SETUP["resolves before setup() is ever called"] = function(name)
  -- Other tests have called setup() by now, so load the module afresh
  local loaded = package.loaded["agentsdk.adapters"]
  MiniTest.finally(function()
    package.loaded["agentsdk.adapters"] = loaded
  end)
  package.loaded["agentsdk.adapters"] = nil
  local adapter = assert(require("agentsdk.adapters").resolve(name))
  eq({ adapter.name, adapter.type }, { name, "http" })
  eq(adapter.capabilities, sdk.adapter(name).capabilities)
end

NO_SETUP["uses only the user's config when there is one"] = function(name)
  agentsdk.setup({ adapters = { [name] = test.adapter({ type = "acp", model = "mine" }) } })
  local adapter = assert(sdk.adapter(name))
  eq({ adapter.name, adapter.type, adapter.model }, { name, "acp", "mine" })
  eq({ adapter.url, adapter.env, adapter.handlers }, {})
  eq(adapter.capabilities.models, {})
end

NO_SETUP["returns the error when the user's config is invalid"] = function(name)
  for _, invalid in ipairs({ false, 1 }) do
    agentsdk.setup({ adapters = { [name] = invalid } })
    local adapter, err = sdk.adapter(name)
    eq(adapter, nil)
    eq(err, ('AgentSDK: adapter "%s" must be a table or the name of a built-in adapter'):format(name))
  end

  agentsdk.setup({ adapters = { [name] = { base = "no_such_builtin" } } })
  local adapter, err = sdk.adapter(name)
  eq(adapter, nil)
  eq(err, ('AgentSDK: adapter "%s" has the base "no_such_builtin", which isn\'t a built-in adapter'):format(name))
end

NO_SETUP["changing the adapter leaves the next one untouched"] = function(name)
  local before = assert(sdk.adapter(name))
  local first = assert(sdk.adapter(name))
  first.url = "changed"
  first.headers.changed = "changed"
  first.opts.stream = "changed"
  first.temp.changed = "changed"
  first.capabilities.models[1] = "changed"
  first.handlers.lifecycle.setup = "changed"
  for _, model in pairs(first.models) do
    model.changed = "changed"
  end
  eq(sdk.adapter(name), before)
end

T["any other name the user hasn't configured returns the error"] = function()
  for _, name in ipairs({ "acp", "init", "http", "ollama", "Copilot", "agentsdk.extensions.copilot" }) do
    local adapter, err = sdk.adapter(name)
    eq(adapter, nil)
    eq(err, ('AgentSDK: no adapter named "%s". Add it to require("agentsdk").setup({ adapters = ... })'):format(name))
  end
end

T["returns nil and an error for an unresolvable built-in"] = function()
  agentsdk.setup({ adapters = { claude = "no_such_builtin" } })
  local adapter, err = sdk.adapter("claude")
  eq(adapter, nil)
  eq(type(err), "string")
  MiniTest.expect.no_equality(err:find("no_such_builtin", 1, true), nil)
end

T["setup replaces the previous adapters"] = function()
  agentsdk.setup({ adapters = { one = test.adapter() } })
  agentsdk.setup({ adapters = { two = test.adapter() } })
  eq(sdk.adapter("one"), nil)
  eq(sdk.adapter("two").name, "two")
end

T["sets name and type"] = function()
  agentsdk.setup({ adapters = { scripted = test.adapter({ type = "acp" }) } })
  local adapter = sdk.adapter("scripted")
  eq(adapter.name, "scripted")
  eq(adapter.type, "acp")
end

T["defaults capabilities"] = function()
  agentsdk.setup({ adapters = { bare = { type = "http", connect = function() end } } })
  eq(sdk.adapter("bare").capabilities, { tools = false, vision = false, reasoning = false, models = {} })
end

T["keeps capabilities the adapter sets"] = function()
  agentsdk.setup({ adapters = { scripted = test.adapter({ capabilities = { tools = true } }) } })
  local capabilities = sdk.adapter("scripted").capabilities
  eq(capabilities.tools, true)
  eq(capabilities.vision, false)
end

T["opts.reasoning sets the reasoning capability over the base's"] = function()
  agentsdk.setup({
    adapters = {
      on = { base = "openai", opts = { reasoning = true } },
      off = { base = "anthropic", opts = { reasoning = false } },
      from_copilot = { base = require("agentsdk.extensions.copilot"), opts = { reasoning = false } },
    },
  })
  eq(sdk.adapter("on").capabilities.reasoning, true)
  eq(sdk.adapter("off").capabilities.reasoning, false)
  eq(sdk.adapter("from_copilot").capabilities.reasoning, false)
end

T["capabilities.reasoning wins over opts.reasoning"] = function()
  agentsdk.setup({
    adapters = {
      on = { base = "openai", opts = { reasoning = false }, capabilities = { reasoning = true } },
      off = { base = "openai", opts = { reasoning = true }, capabilities = { reasoning = false } },
    },
  })
  eq(sdk.adapter("on").capabilities.reasoning, true)
  eq(sdk.adapter("off").capabilities.reasoning, false)
end

T["has_model is true when no models are known"] = function()
  agentsdk.setup({ adapters = { scripted = test.adapter() } })
  eq(sdk.adapter("scripted"):has_model("anything"), true)
end

T["has_model is true for a listed model"] = function()
  agentsdk.setup({ adapters = { scripted = test.adapter({ capabilities = { models = { "a", "b" } } }) } })
  eq(sdk.adapter("scripted"):has_model("b"), true)
end

T["has_model is false for an unlisted model"] = function()
  agentsdk.setup({ adapters = { scripted = test.adapter({ capabilities = { models = { "a", "b" } } }) } })
  eq(sdk.adapter("scripted"):has_model("c"), false)
end

T["changing a returned adapter leaves the next one untouched"] = function()
  local user = test.adapter({ model = "a", capabilities = { models = { "a" } } })
  agentsdk.setup({ adapters = { scripted = user } })

  local first = sdk.adapter("scripted")
  first.model = "changed"
  first.capabilities.models[1] = "changed"
  first.capabilities.tools = true

  local second = sdk.adapter("scripted")
  eq(second.model, "a")
  eq(second.capabilities.models, { "a" })
  eq(second.capabilities.tools, false)
  eq(user.model, "a")
end

T["base merges the user's table over the built-in"] = function()
  agentsdk.setup({ adapters = { custom = { base = "anthropic", env = { other = "X" }, url = "https://example.com" } } })
  local adapter = sdk.adapter("custom")
  eq(adapter.url, "https://example.com")
  eq(adapter.env, { api_key = "ANTHROPIC_API_KEY", other = "X" })
  eq(adapter.base, nil)
  eq(require("agentsdk.adapters.http.anthropic").url, "https://api.anthropic.com/v1/messages")
end

T["a string is shorthand for a base with nothing changed"] = function()
  agentsdk.setup({ adapters = { custom = "anthropic" } })
  eq(sdk.adapter("custom").url, "https://api.anthropic.com/v1/messages")
end

T["base replaces the model list rather than merging it"] = function()
  agentsdk.setup({ adapters = { custom = { base = "anthropic", models = { mine = {} } } } })
  eq(sdk.adapter("custom").models, { mine = {} })
end

T["capabilities list the adapter's models"] = function()
  agentsdk.setup({ adapters = { custom = { base = "openai", models = { b = {}, a = {} } } } })
  local adapter = sdk.adapter("custom")
  eq(adapter.capabilities.models, { "a", "b" })
  eq(adapter:has_model("c"), false)
end

T["a base that isn't a built-in returns an error"] = function()
  agentsdk.setup({ adapters = { custom = { base = "no_such_builtin" } } })
  local adapter, err = sdk.adapter("custom")
  eq(adapter, nil)
  eq(err, 'AgentSDK: adapter "custom" has the base "no_such_builtin", which isn\'t a built-in adapter')
end

T["setup loads no built-in until a plugin asks for one"] = function()
  package.loaded["agentsdk.adapters.http.openai"] = nil
  agentsdk.setup({ adapters = { custom = { base = "openai" } } })
  eq(package.loaded["agentsdk.adapters.http.openai"], nil)
  sdk.adapter("custom")
  eq(type(package.loaded["agentsdk.adapters.http.openai"]), "table")
end

T["session errors without connect"] = function()
  agentsdk.setup({ adapters = { bare = { type = "websocket" } } })
  MiniTest.expect.error(function()
    sdk.session({ adapter = sdk.adapter("bare") })
  end, "connect")
end

---The names in the list from one source, in order
local function listed(source)
  local names = {}
  for _, entry in ipairs(sdk.adapters()) do
    if entry.source == source then
      names[#names + 1] = entry.name
    end
  end
  return names
end

T["adapters() lists the SDK's adapters before setup() is ever called"] = function()
  local loaded = package.loaded["agentsdk.adapters"]
  MiniTest.finally(function()
    package.loaded["agentsdk.adapters"] = loaded
  end)
  package.loaded["agentsdk.adapters"] = nil
  eq(require("agentsdk.adapters").list(), {
    { formatted_name = "Anthropic", name = "anthropic", source = "sdk", type = "http" },
    { formatted_name = "Copilot", name = "copilot", source = "sdk", type = "http" },
    { formatted_name = "Gemini", name = "gemini", source = "sdk", type = "http" },
    { formatted_name = "OpenAI", name = "openai", source = "sdk", type = "http" },
    { formatted_name = "OpenAI Responses", name = "openai_responses", source = "sdk", type = "http" },
  })
end

T["adapters() takes formatted_name only from the user's own table"] = function()
  agentsdk.setup({
    adapters = {
      a = "openai",
      b = { base = "openai" },
      c = { base = require("agentsdk.extensions.copilot") },
      d = { base = "openai", formatted_name = "Mine" },
      e = require("agentsdk.extensions.copilot"),
      f = { base = "openai", formatted_name = 1 },
    },
  })
  local shown = {}
  for _, entry in ipairs(sdk.adapters()) do
    if entry.source == "user" then
      shown[entry.name] = entry.formatted_name
    end
  end
  eq(shown, { a = "a", b = "b", c = "c", d = "Mine", e = "Copilot", f = "f" })
end

T["adapters() leaves out every kind of broken adapter"] = function()
  local broken = {
    { base = "no_such_builtin" },
    { base = { base = "no_such_builtin" } },
    { base = 1 },
    "no_such_builtin",
    false,
    1,
    {},
    { type = "websocket" },
    { base = "openai", opts = 1 },
    { base = "openai", capabilities = 1 },
  }
  for _, value in ipairs(broken) do
    agentsdk.setup({ adapters = { a = "openai", broken = value, z = "acp" } })
    eq(listed("user"), { "a", "z" })
    eq(#listed("sdk"), 5)
  end
end

T["adapters() doesn't list the SDK's adapter in place of a broken one"] = function()
  agentsdk.setup({ adapters = { anthropic = false, openai = { base = "no_such_builtin" } } })
  eq({ listed("user"), listed("sdk") }, { {}, { "copilot", "gemini", "openai_responses" } })
end

T["adapters() skips a config with no name"] = function()
  agentsdk.setup({ adapters = { "openai", mine = "openai" } })
  eq(listed("user"), { "mine" })
end

T["changing the list from adapters() leaves the next one untouched"] = function()
  agentsdk.setup({ adapters = { mine = { base = "openai", formatted_name = "Mine" } } })
  local before = sdk.adapters()
  local first = sdk.adapters()
  first[1].formatted_name = "changed"
  first[2] = nil
  eq(sdk.adapters(), before)
end

return T
