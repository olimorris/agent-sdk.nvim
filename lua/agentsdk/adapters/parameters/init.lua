--=============================================================================
-- Parameters - map the SDK's shared parameters to each API's own fields
--=============================================================================
-- One file per API in this folder, each a table keyed by the SDK's parameter name.
-- Keys a mapping doesn't name pass through unchanged.

---@class agentsdk.adapters.parameters.Mapping
---@field needs? string A model flag, from `models[model].opts`, that must be true for the value to be sent
---@field omit? string[] Values that mean "the provider's default", so nothing is sent
---@field ref string The vendor's documentation for the field
---@field to string|false Where the value goes: a dotted path for an HTTP body, a category for ACP. `false` drops it

local M = {}

---The parameters every adapter understands, and so the only ones a session can set
M.SHARED = { "mode", "model", "thought_level" }

---@param path string
---@param tbl table
---@param value any
local function set_path(path, tbl, value)
  local keys = vim.split(path, ".", { plain = true })
  local node = tbl
  for i = 1, #keys - 1 do
    if value == nil and type(node[keys[i]]) ~= "table" then
      return
    end
    node[keys[i]] = type(node[keys[i]]) == "table" and node[keys[i]] or {}
    node = node[keys[i]]
  end
  node[keys[#keys]] = value
end

---@param target string The mapping's file name, e.g. "openai" or "acp"
---@return table<string, agentsdk.adapters.parameters.Mapping>
function M.mapping(target)
  return require("agentsdk.adapters.parameters." .. target)
end

---@class agentsdk.adapters.parameters.TranslateOpts
---@field model? agentsdk.Model The model's entry in the adapter's `models`, for `needs`
---@field params table
---@field target string The mapping's file name, e.g. "openai" or "acp"

---Turn the SDK's parameters into the target API's
---@param opts agentsdk.adapters.parameters.TranslateOpts
---@return table
function M.translate(opts)
  local model, params, target = opts.model, opts.params, opts.target
  local mapping = M.mapping(target)
  local result = vim.deepcopy(params or {})

  for key, entry in pairs(mapping) do
    local value = result[key]
    result[key] = nil

    if entry.to then
      local allowed = not entry.needs or vim.tbl_get(model or {}, "opts", entry.needs) == true
      if not allowed then
        -- Also clears a value the user set under the vendor's own name, which the model would reject
        set_path(entry.to, result, nil)
      elseif value ~= nil and not vim.list_contains(entry.omit or {}, value) then
        set_path(entry.to, result, value)
      end
    end
  end

  return result
end

return M
