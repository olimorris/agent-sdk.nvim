--=============================================================================
-- Checks the code style rules in AGENTS.md that StyLua can't. Run it with `make lint`
--=============================================================================
local IDEAL, MAX = 80, 120

-- Plugins and custom adapters call these, so they take one opts table (ADR 0029)
local PUBLIC_FILES = {
  ["lua/agentsdk/init.lua"] = true,
  ["lua/agentsdk/permissions.lua"] = true,
  ["lua/agentsdk/session.lua"] = true,
  ["lua/agentsdk/test.lua"] = true,
}
local PUBLIC_NAMES = { ["client:request"] = true, ["connection:request"] = true }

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
  local public = fn.name == "connect" or fn.name:match("%.connect$") or PUBLIC_NAMES[fn.name]
  if (public or (PUBLIC_FILES[path] and fn.exported)) and #params > 1 then
    report(fn.row, errors, ("%s is public, so it takes one opts table"):format(fn.name), path)
  end
end

---Find the functions that have a name, as the others are callbacks whose caller sets the order
---@param source string
---@return { exported: boolean, name: string, params: string[], row: number }[]
local function named_functions(source)
  local root = vim.treesitter.get_string_parser(source, "lua"):parse()[1]:root()
  local query = vim.treesitter.query.parse("lua", "[(function_declaration) (function_definition)] @fn")
  local found = {}
  for _, node in query:iter_captures(root, source) do
    local name, owner = node:field("name")[1], node
    if not name then
      local parent = node:parent()
      if parent and parent:type() == "field" then
        name, owner = parent:field("name")[1], parent
      elseif parent and parent:type() == "expression_list" and parent:parent():type() == "assignment_statement" then
        owner = parent:parent()
        name = owner:named_child(0)
      end
    end

    local params = {}
    for param in node:field("parameters")[1]:iter_children() do
      if param:named() then
        table.insert(params, vim.treesitter.get_node_text(param, source))
      end
    end
    local row = owner:start() + 1
    local text = name and vim.treesitter.get_node_text(name, source)
    -- A table's undocumented function is a callback too, unless it's the public `connect`
    local documented = text and vim.split(source, "\n")[row - 1] or ""
    if text and (owner:type() ~= "field" or text == "connect" or documented:match("^%s*%-%-%-")) then
      -- Exported functions sit on a table, as in `M.setup` or `Session:prompt`
      local exported = text:find("[.:]") ~= nil
      table.insert(found, { exported = exported, name = text, params = params, row = row })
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
