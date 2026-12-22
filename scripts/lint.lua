--=============================================================================
-- Checks the code style rules in AGENTS.md that StyLua can't. Run it with `make lint`
--=============================================================================
local IDEAL, MAX = 80, 120

local errors, warnings = {}, {}

---@param line number
---@param list string[]
---@param message string
---@param path string
local function report(line, list, message, path)
  table.insert(list, ("%s:%d: %s"):format(path, line, message))
end

---Compare names ignoring case, a leading underscore and a trailing `?`
---@param name string
---@return string
local function sort_key(name)
  return (name:lower():gsub("^_", ""):gsub("%?$", ""))
end

---@param names string[]
---@return string|nil expected The right order, or nil when the names are already in it
local function misordered(names)
  local sorted = vim.deepcopy(names)
  table.sort(sorted, function(a, b)
    return sort_key(a) < sort_key(b)
  end)
  return not vim.deep_equal(names, sorted) and table.concat(sorted, ", ") or nil
end

---Read the contiguous `---` lines that end just above a row
---@param lines string[]
---@param row number The function's 1-based line
---@return { params: table[], prose: string[] }
local function docblock(lines, row)
  local first = row
  while first > 1 and lines[first - 1]:match("^%s*%-%-%-[^-]") do
    first = first - 1
  end
  local doc = { params = {}, prose = {} }
  for i = first, row - 1 do
    local text = vim.trim(lines[i])
    local name, kind = text:match("^%-%-%-@param%s+(%S+)%s+(.+)$")
    if name then
      local token = kind:match("^%S+")
      table.insert(doc.params, {
        callback = kind:match("^fun%(") ~= nil or kind:match("^async fun%(") ~= nil or token == "function",
        name = name:gsub("%?$", ""),
        optional = name:sub(-1) == "?" or token:sub(-1) == "?" or token:find("|nil", 1, true) ~= nil,
      })
    elseif not text:match("^%-%-%-%s*[@|]") then
      table.insert(doc.prose, text)
    end
  end
  return doc
end

---Check that params run: required, then optional, then callbacks, each alphabetical
---@param doc { params: table[] }
---@param params string[]
---@return string|nil expected
local function misordered_params(doc, params)
  local by_name = {}
  for _, param in ipairs(doc.params) do
    by_name[param.name] = param
  end
  local function rank(name)
    local param = by_name[name] or {}
    return param.callback and 3 or param.optional and 2 or 1
  end
  local sorted = vim.deepcopy(params)
  table.sort(sorted, function(a, b)
    if rank(a) ~= rank(b) then
      return rank(a) < rank(b)
    end
    return sort_key(a) < sort_key(b)
  end)
  return not vim.deep_equal(params, sorted) and table.concat(sorted, ", ") or nil
end

---Check one named function and its docblock
---@param fn { exported: boolean, name: string, params: string[], row: number }
---@param lines string[]
---@param path string
local function check_function(fn, lines, path)
  local doc = docblock(lines, fn.row)
  if #doc.prose > 1 then
    report(fn.row, errors, ("%s has a %d-line description, keep it to one"):format(fn.name, #doc.prose), path)
  elseif doc.prose[1] and #doc.prose[1] > IDEAL then
    report(fn.row, warnings, ("%s has a %d-character description"):format(fn.name, #doc.prose[1]), path)
  end

  local params = vim.tbl_filter(function(name)
    return name ~= "self" and name ~= "_" and name ~= "..."
  end, fn.params)
  if #doc.params > 0 then
    local documented = vim.tbl_filter(
      function(name)
        return name ~= "self" and name ~= "..."
      end,
      vim.tbl_map(function(param)
        return param.name
      end, doc.params)
    )
    if not vim.deep_equal(documented, params) then
      report(fn.row, errors, ("%s's @param lines don't match its params"):format(fn.name), path)
    end
  end

  if not vim.startswith(path, "lua/") then
    return
  end
  local expected = misordered_params(doc, params)
  if expected then
    report(fn.row, errors, ("%s's params should be ordered: %s"):format(fn.name, expected), path)
  end
  local count = #vim.tbl_filter(function(name)
    return name ~= "self" and name ~= "_"
  end, fn.params)
  if fn.exported and count > 1 then
    report(fn.row, errors, ("%s takes %d params, give it one opts table (ADR 0029)"):format(fn.name, count), path)
  end
end

---Whether a table is the module itself, as in `return { ... }` or `local M = { ... }`
---@param source string
---@param tbl TSNode
---@param module? string The name the file returns
---@return boolean
local function is_module(source, tbl, module)
  local statement = tbl:parent() and tbl:parent():parent()
  if not statement or tbl:parent():type() ~= "expression_list" then
    return false
  end
  if statement:type() == "return_statement" then
    return statement:parent():type() == "chunk"
  end
  return statement:type() == "assignment_statement"
    and module ~= nil
    and vim.treesitter.get_node_text(statement:named_child(0), source) == module
end

---Find the functions that have a name, as the others are callbacks whose caller sets the order
---@param source string
---@return { exported: boolean, name: string, params: string[], row: number }[]
local function named_functions(source)
  local lines = vim.split(source, "\n")
  local root = vim.treesitter.get_string_parser(source, "lua"):parse()[1]:root()
  local found, locals = {}, {}
  local module = source:match("\nreturn ([%a_][%w_]*)%s*$") or source:match("\nreturn setmetatable%(([%a_][%w_]*)")

  local function text(node)
    return vim.treesitter.get_node_text(node, source)
  end

  local function add(fn)
    -- Exported functions sit on a module or class, as in `M.setup`, or are an adapter's `connect`
    fn.exported = fn.exported or fn.name == "connect" or fn.name:find("[.:%[]") ~= nil
    table.insert(found, fn)
    if not fn.exported then
      locals[fn.name] = fn
    end
  end

  ---Get the name a value is given, and the statement or field that gives it
  local function target(node)
    local parent = node:parent()
    if parent:type() == "field" and parent:field("name")[1] then
      return parent:field("name")[1], parent
    end
    if parent:type() == "expression_list" and parent:parent():type() == "assignment_statement" then
      return parent:parent():named_child(0), parent:parent()
    end
  end

  local functions = vim.treesitter.query.parse("lua", "[(function_declaration) (function_definition)] @fn")
  for _, node in functions:iter_captures(root, source) do
    local name, owner = node:field("name")[1], node
    if not name then
      name, owner = target(node)
    end
    if name then
      local params = {}
      for param in node:field("parameters")[1]:iter_children() do
        if param:named() then
          table.insert(params, text(param))
        end
      end
      local row = owner:start() + 1
      local is_field = owner:type() == "field"
      local exported = is_field and is_module(source, owner:parent(), module)
      local documented = (lines[row - 1] or ""):match("^%s*%-%-%-") ~= nil
      -- A table's undocumented function is a callback too, unless the table is the module
      if not is_field or exported or documented or text(name) == "connect" then
        add({ exported = exported, name = text(name), params = params, row = row })
      end
    end
  end

  -- A local function can also be put on the module by name, as in `M.get = get`
  for _, node in vim.treesitter.query.parse("lua", "(identifier) @id"):iter_captures(root, source) do
    local fn = locals[text(node)]
    local name, owner = nil, nil
    if fn then
      name, owner = target(node)
    end
    if name and not name:equal(node) then
      local is_field = owner:type() == "field"
      if is_field and is_module(source, owner:parent(), module) or text(name):find("[.%[]") then
        table.insert(found, { exported = true, name = text(name), params = fn.params, row = owner:start() + 1 })
      end
    end
  end
  return found
end

---Check the annotations that don't belong to a function
---@param lines string[]
---@param path string
local function check_annotations(lines, path)
  local fields = {}
  for row, line in ipairs(lines) do
    local annotation = line:match("^%s*%-%-%-[^-]") ~= nil
    if annotation and #line > MAX then
      report(row, errors, ("annotation is %d characters, over %d"):format(#line, MAX), path)
    end

    for body in (annotation and line or ""):gmatch("{([^{}]*:[^{}]*)}") do
      local keys = {}
      -- Commas inside `fun(...)` and `table<...>` don't separate keys
      for part in vim.gsplit(body:gsub("%b()", ""):gsub("%b<>", ""), ",") do
        table.insert(keys, part:match("^%s*([%w_]+%??)%s*:"))
      end
      local expected = misordered(keys)
      if expected then
        report(row, errors, "table keys should be ordered: " .. expected, path)
      end
    end

    local field = line:match("^%s*%-%-%-@field%s+(%S+)")
    if field then
      -- Private fields follow the public ones
      if not vim.startswith(field, "_") and not vim.startswith(field, "[") then
        table.insert(fields, field)
      end
    elseif #fields > 0 then
      local expected = misordered(fields)
      if expected then
        report(row - 1, errors, "fields should be ordered: " .. expected, path)
      end
      fields = {}
    end
  end
end

for _, dir in ipairs({ "lua", "tests" }) do
  local paths = vim.fn.glob(dir .. "/**/*.lua", true, true)
  table.sort(paths)
  for _, path in ipairs(paths) do
    local lines = vim.fn.readfile(path)
    check_annotations(lines, path)
    for _, fn in ipairs(named_functions(table.concat(lines, "\n"))) do
      check_function(fn, lines, path)
    end
  end
end

for _, warning in ipairs(warnings) do
  print("warning: " .. warning .. (", aim for under %d"):format(IDEAL))
end
for _, message in ipairs(errors) do
  print("error: " .. message)
end
print(("%d errors, %d warnings"):format(#errors, #warnings))
os.exit(#errors == 0 and 0 or 1)
