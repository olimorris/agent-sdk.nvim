local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

---Lint one module in an empty project and return the exit code and output
---@param source string
---@return number code, string output
local function lint(source)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/lua", "p")
  vim.fn.writefile(vim.split(source, "\n"), dir .. "/lua/example.lua")
  local script = vim.fn.fnamemodify("scripts/lint.lua", ":p")
  local result = vim.system({ vim.v.progpath, "--clean", "-l", script }, { cwd = dir, text = true }):wait()
  return result.code, result.stdout .. result.stderr
end

---@param cases table<string, string>
---@param expected string|nil The error each case must report, or nil when it must pass
local function check(cases, expected)
  for name, source in pairs(cases) do
    local code, output = lint(source)
    local found = expected == nil or output:find(expected, 1, true) ~= nil
    eq({ name, code, found }, { name, expected and 1 or 0, true })
  end
end

T["a module function with several params fails, however it's written"] = function()
  check({
    alias = "local M = {}\nlocal function a(x, y) end\nM.a = a\nreturn M",
    assigned = "local M = {}\nM.a = function(x, y) end\nreturn M",
    bracket = 'local M = {}\nM["a"] = function(x, y) end\nreturn M',
    connect = "return { handlers = {}, connect = function(x, y) end }",
    declared = "local M = {}\nfunction M.a(x, y) end\nreturn M",
    method = "local M = {}\nfunction M:a(x, y) end\nreturn M",
    module_table = "local M = { a = function(x, y) end }\nreturn M",
    returned_alias = "local function a(x, y) end\nreturn { a = a }",
    returned_table = "return { a = function(x, y) end }",
    varargs = "local M = {}\nfunction M.a(x, ...) end\nreturn M",
  }, "takes 2 params")
end

T["locals, callbacks and adapter handlers can take several params"] = function()
  check({
    callback = "local M = {}\nM.on = { done = function(x, y) end }\nreturn M",
    handler = "return { handlers = { setup = function(self, args) end } }",
    ["local"] = "local M = {}\nlocal function a(x, y) end\na(1, 2)\nreturn M",
  })
end

T["docblocks and ordering are checked"] = function()
  check({ lines = "---One\n---Two\nlocal function a() end" }, "2-line description")
  check({ long = "---@param a string " .. ("x"):rep(120) .. "\nlocal function f(a) end" }, "over 120")
  check({ params = "local function a(y, x) end" }, "ordered: x, y")
  check({ fields = "---@class A\n---@field b string\n---@field a string\n" }, "ordered: a, b")
  check({ keys = "---@type { b: string, a: string }\nlocal a = {}" }, "ordered: a, b")
  check({ names = "---@param b string\nlocal function f(a) end" }, "don't match")
end

return T
