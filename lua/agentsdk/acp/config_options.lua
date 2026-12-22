--=============================================================================
-- Session config options - Adapted from CodeCompanion's codecompanion/interactions/chat/acp/defaults.lua
--=============================================================================
local M = {}

---Flatten grouped select options into a list of values
---@param options table[]
---@return table[]
function M.flatten(options)
  return vim
    .iter(options or {})
    :map(function(item)
      -- Ref: https://agentclientprotocol.com/protocol/schema#sessionconfigselectgroup
      return item.group and item.options or { item }
    end)
    :flatten()
    :totable()
end

---@param opts { category: string, config_options: table[] }
---@return table|nil
function M.find(opts)
  local category, config_options = opts.category, opts.config_options
  for _, opt in ipairs(config_options or {}) do
    if opt.category == category and opt.type == "select" then
      return opt
    end
  end
end

---@param opt table
---@return string[]
function M.values(opt)
  return vim.tbl_map(function(val)
    return val.value
  end, M.flatten(opt.options))
end

---Match a user's value against an option's values or names, ignoring case
---@param opt table
---@param value string
---@return string|nil
local function resolve(opt, value)
  local wanted = value:lower()
  for _, val in ipairs(M.flatten(opt.options)) do
    if val.value == value or tostring(val.value):lower() == wanted or tostring(val.name):lower() == wanted then
      return val.value
    end
  end
end

---List the desired option categories, with the model first
---@param desired table
---@return string[]
function M.categories(desired)
  local categories = vim.tbl_keys(desired)
  -- Some agents offer different options per model
  table.sort(categories, function(a, b)
    if (a == "model") ~= (b == "model") then
      return a == "model"
    end
    return a < b
  end)
  return categories
end

---The `session/set_option` change a desired value needs, if any
---@param opts { category: string, config_options: table[], value: string }
---@return { id: string, value: string }|nil change, string|nil err
function M.change(opts)
  local category, config_options, value = opts.category, opts.config_options, opts.value
  local opt = M.find({ category = category, config_options = config_options })
  if not opt then
    return nil, ("the agent has no %s option"):format(category)
  end
  local resolved = resolve(opt, value)
  if not resolved then
    return nil,
      ("%s isn't one of the agent's %s options: %s"):format(value, category, table.concat(M.values(opt), ", "))
  end
  if resolved ~= opt.currentValue then
    return { id = opt.id, value = resolved }
  end
end

return M
