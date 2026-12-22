vim.opt.runtimepath:append(vim.fn.getcwd())
vim.opt.runtimepath:append(vim.fn.getcwd() .. "/deps/mini.nvim")

require("mini.test").setup()

-- Tests mustn't write to the developer's own agentsdk.log
vim.log.set_level(require("agentsdk.log"), vim.log.levels.OFF)

-- Nor to the developer's own saved sessions
local saved = vim.fn.tempname()
vim.g.agentsdk_test_sessions = saved
require("agentsdk.store").root = function()
  return saved
end

require("agentsdk.http").Client.static.methods.post.default = function()
  error("Test attempted a real HTTP request")
end

require("agentsdk.acp").system = function()
  error("Test attempted to start a real agent")
end

-- The next release's contract names a version that isn't out yet, which use() would refuse
local version = require("agentsdk.version")
for name in vim.fs.dir("tests/contracts") do
  local major, minor = name:match("^test_(%d+)_(%d+)%.lua$")
  local contract = major and ("%s.%s.0"):format(major, minor)
  if contract and vim.version.gt(contract, version.current) then
    version.current = contract
  end
end
