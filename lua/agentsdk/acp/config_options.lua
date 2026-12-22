--=============================================================================
-- Session config options - Adapted from CodeCompanion's codecompanion/interactions/chat/acp/defaults.lua
--=============================================================================
local parameters = require("agentsdk.adapters.parameters")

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
  -- One choice's name can be another's value
  if vim.list_contains(M.values(opt), value) then
    return value
  end
  local wanted = value:lower()
  for _, val in ipairs(M.flatten(opt.options)) do
    if tostring(val.value):lower() == wanted or tostring(val.name):lower() == wanted then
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

---Pair each option that has a list of values with the id a plugin knows it by
---@param config_options table[]
---@return { id: string, option: table }[]
local function identify(config_options)
  local named, taken = {}, {}
  for _, opt in ipairs(config_options) do
    if opt.type == "select" and type(opt.options) == "table" then
      local shared = vim.list_contains(parameters.SHARED, opt.category) and not taken[opt.category]
      if shared then
        taken[opt.category] = true
      end
      table.insert(named, { id = shared and opt.category or opt.id, option = opt })
    end
  end
  return named
end

---Find an option by the id a plugin knows it by
---@param opts { config_options: table[], id: string }
---@return table|nil
function M.find_by_id(opts)
  for _, item in ipairs(identify(opts.config_options)) do
    if item.id == opts.id then
      return item.option
    end
  end
end

---Turn the agent's options into the ones a plugin sees
---@param config_options table[]
---@return agentsdk.Option[]
function M.list(config_options)
  local function name_of(fallback, item)
    return type(item.name) == "string" and item.name or fallback
  end
  return vim.tbl_map(function(item)
    return {
      id = item.id,
      name = name_of(item.id, item.option),
      value = type(item.option.currentValue) == "string" and item.option.currentValue or nil,
      choices = vim.tbl_map(function(choice)
        return { value = choice.value, name = name_of(choice.value, choice) }
      end, M.flatten(item.option.options)),
    }
  end, identify(config_options))
end

---The change that gives an option a value, or nil when it already has it
---@param name string The option's name in an error
---@param value string
---@param opt table|nil
---@return { id: string, value: string }|nil change, string|nil err
local function change_to(name, value, opt)
  if not opt then
    return nil, ("the agent has no %s option"):format(name)
  end
  local resolved = resolve(opt, value)
  if not resolved then
    return nil, ("%s isn't one of the agent's %s options: %s"):format(value, name, table.concat(M.values(opt), ", "))
  end
  if resolved ~= opt.currentValue then
    return { id = opt.id, value = resolved }
  end
end

---The change a plugin's new value for an option needs, if any
---@param opts { config_options: table[], id: string, value: string }
---@return { id: string, value: string }|nil change, string|nil err
function M.change_by_id(opts)
  return change_to(opts.id, opts.value, M.find_by_id({ config_options = opts.config_options, id = opts.id }))
end

---The `session/set_config_option` change a desired value needs, if any
---@param opts { category: string, config_options: table[], value: string }
---@return { id: string, value: string }|nil change, string|nil err
function M.change(opts)
  local category, config_options, value = opts.category, opts.config_options, opts.value
  return change_to(category, value, M.find({ category = category, config_options = config_options }))
end

return M
