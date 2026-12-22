--=============================================================================
-- HTTP adapters - Ported from CodeCompanion's codecompanion/adapters/http/init.lua
--=============================================================================

---@class agentsdk.HTTPAdapter
---@field env? table
---@field env_replaced? table
---@field formatted_name string
---@field handlers agentsdk.HTTPAdapter.Handlers
---@field headers table
---@field model? string The default model, which a session's `model` replaces
---@field models? table<string, agentsdk.Model>
---@field name string
---@field opts table
---@field parameters? table
---@field raw? string[]
---@field roles { llm: string, user: string }
---@field schema? table
---@field temp? table
---@field type "http"
---@field url string

---@class agentsdk.HTTPAdapter.Handlers.Lifecycle
---@field fetch_models? async fun(self): string[]|nil, string|nil
---@field on_exit? fun(self, args: { data: table })
---@field setup? fun(self): boolean

---@class agentsdk.HTTPAdapter.Handlers.Request
---@field build_body? function
---@field build_messages? function
---@field build_parameters? function
---@field build_reasoning? function
---@field build_tools? function

---@class agentsdk.HTTPAdapter.Handlers
---@field lifecycle? agentsdk.HTTPAdapter.Handlers.Lifecycle
---@field request? agentsdk.HTTPAdapter.Handlers.Request
---@field response? { parse_chat?: function, parse_meta?: function, parse_tokens?: function }
---@field tools? { format_calls?: function }

local M = {}

local CATEGORIES = { "lifecycle", "request", "response", "tools" }

---@param opts { adapter: agentsdk.HTTPAdapter, name: string }
---@return function|nil
function M.get_handler(opts)
  local adapter, name = opts.adapter, opts.name
  for _, category in ipairs(CATEGORIES) do
    local handlers = adapter.handlers and adapter.handlers[category]
    if handlers and handlers[name] then
      return handlers[name]
    end
  end
end

---@param opts { adapter: agentsdk.HTTPAdapter, args?: table, name: string }
---@return any|nil
function M.call_handler(opts)
  local adapter, args, name = opts.adapter, opts.args, opts.name
  local handler = M.get_handler({ adapter = adapter, name = name })
  if handler then
    return handler(adapter, args or {})
  end
end

---Turn the schema's defaults into settings
---@param adapter agentsdk.HTTPAdapter
---@return table
function M.make_from_schema(adapter)
  local settings = {}
  for key, value in pairs(adapter.schema or {}) do
    if type(value.enabled) ~= "function" or value.enabled(adapter) then
      local default = value.default
      if type(default) == "function" then
        default = default(adapter)
      end
      if default ~= nil then
        settings[key] = default
      end
    end
  end
  return settings
end

---Write each setting to where its schema entry's `mapping` points
---@param opts { adapter: agentsdk.HTTPAdapter, settings?: table }
---@return agentsdk.HTTPAdapter
function M.map_schema_to_params(opts)
  local adapter, settings = opts.adapter, opts.settings
  settings = settings or M.make_from_schema(adapter)

  for k, v in pairs(settings) do
    local mapping = adapter.schema[k] and adapter.schema[k].mapping
    if mapping then
      local current = adapter
      for segment in mapping:gmatch("[^.]+") do
        current[segment] = current[segment] or {}
        current = current[segment]
      end

      local key_segments = vim.split(k, ".", { plain = true })
      for i = 1, #key_segments - 1 do
        current[key_segments[i]] = current[key_segments[i]] or {}
        current = current[key_segments[i]]
      end
      current[key_segments[#key_segments]] = v
    end
  end

  return adapter
end

---Replace roles in the messages with the adapter's defined roles
---@param opts { messages: table, roles: table }
---@return table
function M.map_roles(opts)
  local messages, roles = opts.messages, opts.roles
  for _, message in ipairs(messages) do
    if message.role then
      message.role = roles[message.role:lower()] or message.role
    end
  end
  return messages
end

return M
