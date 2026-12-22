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

return T
