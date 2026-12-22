--=============================================================================
-- ACP - one adapter for every ACP agent. A user's config names the command,
-- the credentials and, if the agent needs one, the auth method
--=============================================================================
local helpers = require("agentsdk.adapters.acp.helpers")

---@type agentsdk.ACPAdapter
return {
  name = "acp",
  formatted_name = "ACP",
  type = "acp",
  roles = {
    llm = "assistant",
    user = "user",
  },
  opts = {
    reasoning = true,
    vision = true,
  },
  commands = {},
  defaults = {
    mcpServers = {},
    timeout = 20000,
  },
  env = {},
  initialize = {
    protocolVersion = 1,
    clientCapabilities = {
      fs = { readTextFile = false, writeTextFile = false },
      terminal = false,
    },
    clientInfo = {
      name = "agentsdk.nvim",
      version = require("agentsdk.version").current,
    },
  },
  handlers = {
    lifecycle = {
      setup = function(self)
        -- An unset variable resolves to its own name, which the agent would read as a credential
        for key, value in pairs(self.env_replaced or {}) do
          -- An empty string the user set themselves is passed on
          local set_to_empty = (self.env or {})[key] == ""
          if value == key or (value == "" and not set_to_empty) then
            self.env_replaced[key] = nil
          end
        end
        return true
      end,
    },

    request = {
      build_messages = helpers.build_messages,
    },
  },
}
