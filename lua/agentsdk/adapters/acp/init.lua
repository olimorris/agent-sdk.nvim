---@class agentsdk.ACPAdapter
---@field command? string[] The command that starts the agent, resolved from `commands`
---@field commands { default: string[], selected?: string[], [string]: string[] }
---@field defaults? agentsdk.ACPAdapter.Defaults
---@field env? table
---@field env_replaced? table
---@field formatted_name string
---@field handlers? agentsdk.ACPAdapter.Handlers
---@field initialize table The params sent with `initialize`. CodeCompanion calls this `parameters`
---@field name string
---@field opts? table
---@field parameters? table<string, string> The agent's config options by category, merged over the defaults
---@field roles table
---@field type "acp"

---@class agentsdk.ACPAdapter.Defaults
---@field auth_method? string
---@field mcpServers? table
---@field session_config_options? table<string, string>
---@field timeout? number

---@class agentsdk.ACPAdapter.Handlers.Lifecycle
---@field auth? fun(self): boolean
---@field on_exit? fun(self, args: { code: number })
---@field setup? fun(self): boolean
---@field teardown? fun(self)

---@class agentsdk.ACPAdapter.Handlers
---@field lifecycle? agentsdk.ACPAdapter.Handlers.Lifecycle
---@field request? { build_messages?: (fun(self, args: { capabilities: table, messages: table }): table) }

local Adapter = {}

---@param opts { adapter: agentsdk.ACPAdapter, name: string }
---@return function|nil
function Adapter.get_handler(opts)
  local adapter, name = opts.adapter, opts.name
  for _, category in ipairs({ "lifecycle", "request" }) do
    local handlers = adapter.handlers and adapter.handlers[category]
    if handlers and handlers[name] then
      return handlers[name]
    end
  end
end

---@param opts { adapter: agentsdk.ACPAdapter, args?: table, name: string }
---@return any|nil
function Adapter.call_handler(opts)
  local adapter, args, name = opts.adapter, opts.args, opts.name
  local handler = Adapter.get_handler({ adapter = adapter, name = name })
  if handler then
    return handler(adapter, args or {})
  end
end

return Adapter
