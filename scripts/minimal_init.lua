vim.opt.runtimepath:append(vim.fn.getcwd())
vim.opt.runtimepath:append(vim.fn.getcwd() .. "/deps/mini.nvim")

require("mini.test").setup()

-- Tests mustn't write to the developer's own agentsdk.log
vim.log.set_level(require("agentsdk.log"), vim.log.levels.OFF)

-- Nor to the developer's own saved sessions
local saved = vim.fn.tempname()
require("agentsdk.store").root = function()
  return saved
end

require("agentsdk.http").Client.static.methods.post.default = function()
  error("Test attempted a real HTTP request")
end

require("agentsdk.acp").system = function()
  error("Test attempted to start a real agent")
end
