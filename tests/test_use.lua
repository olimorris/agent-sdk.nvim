local agentsdk = require("agentsdk")
local version = require("agentsdk.version")

local eq = MiniTest.expect.equality
local original = vim.deepcopy(version)

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      version.current, version.oldest = "0.6.2", "0.5"
    end,
    post_once = function()
      version.current, version.oldest = original.current, original.oldest
    end,
  },
})

local function use(wanted)
  local ok, result = pcall(agentsdk.use, { plugin = "your_plugin", version = wanted })
  return ok and type(result.session) == "function" or result
end

T["gives the API to every version from the oldest supported to the installed one"] = function()
  for _, wanted in ipairs({ "0.5", "0.5.9", "0.6", "0.6.2" }) do
    eq(use(wanted), true)
  end
end

T["gives the latest API to a plugin that names no version"] = function()
  eq(use(nil), true)
  eq(use("latest"), true)
end

T["gives the latest API to a plugin whose version is no longer supported, and warns the user once"] = function()
  local notify, seen = vim.notify, {}
  MiniTest.finally(function()
    vim.notify = notify
  end)
  vim.notify = function(message, level)
    seen[#seen + 1] = { message, level }
  end
  eq({ use("0.5"), #seen }, { true, 0 })
  eq({ use("0.4"), use("0.4") }, { true, true })
  eq(seen, {
    {
      "your_plugin was built for AgentSDK 0.4, which 0.6.2 no longer supports. If something breaks, update your_plugin",
      vim.log.levels.WARN,
    },
  })
end

T["tells the user to update AgentSDK when the plugin needs a newer one"] = function()
  local expected = "your_plugin needs AgentSDK %s, but 0.6.2 is installed. Update AgentSDK"
  for _, wanted in ipairs({ "0.6.3", "0.7", "1.0" }) do
    eq(use(wanted), expected:format(wanted))
  end
end

T["tells the user to update Neovim when it's too old"] = function()
  local has, installed = vim.fn.has, vim.version
  MiniTest.finally(function()
    vim.fn.has, vim.version = has, installed
  end)
  vim.fn.has = function(feature)
    return feature == "nvim-0.13" and 0 or has(feature)
  end
  vim.version = function()
    return "0.12.7"
  end
  local ok, err = pcall(dofile, "lua/agentsdk/init.lua")
  eq({ ok, err }, { false, "AgentSDK needs Neovim 0.13 or later, but 0.12.7 is installed. Update Neovim" })
end

T["compares versions as numbers"] = function()
  version.current = "0.10.0"
  eq(use("0.9"), true)
end

T["rejects a version it can't compare"] = function()
  for _, wanted in ipairs({ "0.6.*", ">=0.5", "newest", 0.6 }) do
    eq(use(wanted):find("asked for version", 1, true) ~= nil, true)
  end
end

T["rejects a plugin with no name"] = function()
  MiniTest.expect.error(function()
    agentsdk.use({ version = "0.6" })
  end, "needs your plugin's name")
end

T["gives the latest API to a plugin that skips use()"] = function()
  local latest = agentsdk.use({ plugin = "your_plugin" })
  for _, name in ipairs({ "adapter", "log", "past_sessions", "permissions", "session" }) do
    eq({ name, agentsdk[name] ~= nil, agentsdk[name] == latest[name] }, { name, true, true })
  end
  eq(agentsdk.no_such_function, nil)
end

return T
