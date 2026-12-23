local M = {}

---@class agentsdk.Capabilities
---@field models string[]
---@field reasoning boolean The adapter can deliver reasoning, whether or not the current model reasons
---@field tools boolean
---@field vision boolean

---@class agentsdk.Model
---@field formatted_name? string
---@field meta? { context_window?: number, max_tokens?: number }
---@field opts? { can_reason?: boolean, has_vision?: boolean }

---@class agentsdk.Adapter
---@field capabilities agentsdk.Capabilities
---@field connect fun(opts: agentsdk.ConnectOpts): agentsdk.Connection
---@field has_model fun(self: agentsdk.Adapter, model: string): boolean
---@field model string?
---@field name string
---@field past_sessions (async fun(adapter: agentsdk.Adapter): agentsdk.PastSession[]?, string?)?
---@field type "http"|"acp"

---@class agentsdk.PastSession
---@field id string The agent's own id, for `session:resume()`
---@field title string?
---@field updated_at string? When it was last used, as an ISO 8601 timestamp

---An adapter the user can pick, as sdk.adapters() lists it
---@class agentsdk.AdapterEntry
---@field formatted_name string The name to show
---@field name string The name to pass to sdk.adapter()
---@field source "user"|"sdk" Whether it's from setup(), or one the SDK provides with no setup
---@field type "http"|"acp"

local configured = {}

-- What a name means when the user hasn't configured it. `acp` isn't here, as it needs a command to run
local NO_SETUP = {
  anthropic = "agentsdk.adapters.http.anthropic",
  copilot = "agentsdk.extensions.copilot",
  gemini = "agentsdk.adapters.http.gemini",
  openai = "agentsdk.adapters.http.openai",
  openai_responses = "agentsdk.adapters.http.openai_responses",
}

local Adapter = {}
Adapter.__index = Adapter

---Whether the adapter serves a model, true when its models aren't known
---@param model string
---@return boolean
function Adapter:has_model(model)
  local models = self.capabilities.models
  return #models == 0 or vim.tbl_contains(models, model)
end

---@return agentsdk.Capabilities
function M.default_capabilities()
  return { tools = false, vision = false, reasoning = false, models = {} }
end

---@param adapters table<string, table|string>?
function M.configure(adapters)
  configured = adapters or {}
end

---@param name string
---@return table?
local function load_builtin(name)
  for _, kind in ipairs({ "http", "acp" }) do
    local ok, adapter = pcall(require, ("agentsdk.adapters.%s.%s"):format(kind, name))
    if ok and type(adapter) == "table" then
      return adapter
    end
  end
end

---Find an adapter by name, in the user's config first and then in the SDK's own
---@param name string
---@return agentsdk.Adapter?, string?
function M.resolve(name)
  local value = configured[name]
  if value == nil and NO_SETUP[name] then
    value = require(NO_SETUP[name])
  end
  if value == nil then
    return nil,
      ('AgentSDK: no adapter named "%s". Add it to require("agentsdk").setup({ adapters = ... })'):format(
        tostring(name)
      )
  end

  if type(value) == "string" then
    value = { base = value }
  end
  if type(value) ~= "table" then
    return nil, ('AgentSDK: adapter "%s" must be a table or the name of a built-in adapter'):format(name)
  end

  local adapter, err = M.from_base(value)
  if not adapter then
    return nil, ('AgentSDK: adapter "%s" %s'):format(name, err)
  end
  adapter.name = name
  -- The session sends its model with every request, so without this the user's parameters.model would never win
  if type(adapter.parameters) == "table" and type(adapter.parameters.model) == "string" then
    adapter.model = adapter.parameters.model
  end
  local opts = adapter.opts or {}
  local models = type(adapter.models) == "table" and vim.tbl_keys(adapter.models) or {}
  table.sort(models)
  adapter.capabilities = vim.tbl_deep_extend("force", M.default_capabilities(), {
    tools = opts.tools == true,
    vision = opts.vision == true,
    reasoning = opts.reasoning == true,
    models = models,
  }, adapter.capabilities or {})
  if adapter.type == "http" and adapter.connect == nil then
    adapter.connect = require("agentsdk.http").connect
  elseif adapter.type == "acp" and adapter.connect == nil then
    local acp = require("agentsdk.acp")
    adapter.connect = acp.connect
    adapter.past_sessions = adapter.past_sessions or acp.past_sessions
  end
  if adapter.type == "http" and adapter.past_sessions == nil then
    adapter.past_sessions = require("agentsdk.store").past_sessions
  end
  return setmetatable(adapter, Adapter)
end

---Describe one adapter for the list, or return nil when it can't be picked
---@param name string
---@param source "user"|"sdk"
---@return agentsdk.AdapterEntry?
local function describe(name, source)
  -- A mistake such as `opts = 1` raises rather than returning an error, and mustn't hide the other adapters
  local ok, adapter = pcall(M.resolve, name)
  -- A session can't use any other type, though resolve() lets one through
  if not ok or not adapter or (adapter.type ~= "http" and adapter.type ~= "acp") then
    return nil
  end

  local formatted_name = adapter.formatted_name
  if source == "user" then
    -- The resolved name can be the base's, which would show DeepSeek built on openai as "OpenAI"
    local config = configured[name]
    formatted_name = type(config) == "table" and config.formatted_name
  end
  return {
    formatted_name = type(formatted_name) == "string" and formatted_name or name,
    name = name,
    source = source,
    type = adapter.type,
  }
end

---List the adapters the user can pick, theirs first and then the SDK's own
---@return agentsdk.AdapterEntry[]
function M.list()
  -- A list like `adapters = { "openai" }` has numbers for keys, which aren't names a user can type
  local users = vim.tbl_filter(function(name)
    return type(name) == "string"
  end, vim.tbl_keys(configured))
  -- The user's config replaces the SDK's adapter even when it's broken, as in resolve()
  local sdks = vim.tbl_filter(function(name)
    return configured[name] == nil
  end, vim.tbl_keys(NO_SETUP))
  table.sort(users)
  table.sort(sdks)

  local entries = {}
  for _, name in ipairs(users) do
    entries[#entries + 1] = describe(name, "user")
  end
  for _, name in ipairs(sdks) do
    entries[#entries + 1] = describe(name, "sdk")
  end
  return entries
end

---Copy the adapter `config.base` names and merge the rest of `config` over it
---@param config table
---@return table|nil adapter, string|nil err
function M.from_base(config)
  local overrides = vim.deepcopy(config)
  local name = overrides.base
  overrides.base = nil
  if name == nil then
    -- Without a base, the config is a complete adapter
    return overrides
  end

  local base, err
  if type(name) == "table" then
    -- The base is another config, like an extension the SDK ships
    base, err = M.from_base(name)
    if not base then
      return nil, err
    end
  else
    base = type(name) == "string" and load_builtin(name)
  end
  if not base then
    return nil, ('has the base "%s", which isn\'t a built-in adapter'):format(tostring(name))
  end

  local adapter = vim.tbl_deep_extend("force", vim.deepcopy(base), overrides)

  -- Merging would leave the base's models in the list, e.g. GPT models for DeepSeek built on openai
  -- The base's fetcher would replace that list with the base's endpoint's models, so it goes too
  -- An empty `models` lists nothing yet, so the fetcher stays to fill it, e.g. for Ollama's installed models
  if overrides.models ~= nil then
    adapter.models = overrides.models
    local empty = type(overrides.models) == "table" and next(overrides.models) == nil
    local own = type(overrides.handlers) == "table"
      and type(overrides.handlers.lifecycle) == "table"
      and overrides.handlers.lifecycle.fetch_models
    if not empty and not own and type(adapter.handlers) == "table" and type(adapter.handlers.lifecycle) == "table" then
      adapter.handlers.lifecycle.fetch_models = nil
    end
  end

  return adapter
end

return M
