--=============================================================================
-- Copilot models - Ported from CodeCompanion's codecompanion/adapters/http/copilot/get_models.lua
-- and the `from_copilot` transform in codecompanion/adapters/utils/models/transform.lua
--=============================================================================
local log = require("agentsdk.log")

local M = {}

M.API_VERSION = "2025-10-01"

---@class agentsdk.CopilotModel: agentsdk.Model
---@field endpoint "completions"|"responses"
---@field opts { can_stream?: boolean, can_use_tools?: boolean, has_vision?: boolean }
---@field vendor? string

---Lets GitHub pick the model. It's always there, even when the list can't be fetched
---@type agentsdk.CopilotModel
M.AUTO = {
  formatted_name = "Auto",
  endpoint = "completions",
  opts = { can_stream = true, can_use_tools = true, has_vision = true },
}

---The models of the last fetch, and the token they were fetched with
---@type { models: table<string, agentsdk.CopilotModel>|nil, token: string|nil }
M.cache = { token = nil, models = nil }

local lock = vim.async.semaphore(1)

function M.clear()
  M.cache = { token = nil, models = nil }
end

---Turn an entry of Copilot's `/models` into the SDK's shape, if it can chat
---@param model table
---@return string|nil id, agentsdk.CopilotModel|nil entry
local function transform(model)
  if type(model) ~= "table" or type(model.id) ~= "string" or model.model_picker_enabled == false then
    return nil
  end

  local capabilities = type(model.capabilities) == "table" and model.capabilities or {}
  local kind = capabilities.type
  if type(kind) == "string" and kind ~= "chat" then
    return nil
  end
  if type(kind) == "table" and not vim.tbl_contains(kind, "chat") then
    return nil
  end

  local endpoint = "completions"
  for _, supported in ipairs(type(model.supported_endpoints) == "table" and model.supported_endpoints or {}) do
    if supported == "/responses" or supported == "responses" then
      endpoint = "responses"
      break
    end
  end

  local supports = type(capabilities.supports) == "table" and capabilities.supports or {}
  local limits = type(capabilities.limits) == "table" and capabilities.limits or nil

  return model.id,
    {
      formatted_name = model.name or model.id,
      endpoint = endpoint,
      vendor = model.vendor,
      meta = limits and {
        context_window = limits.max_context_window_tokens,
        max_tokens = limits.max_output_tokens,
      } or nil,
      opts = {
        can_stream = supports.streaming == true,
        can_use_tools = supports.tool_calls == true,
        has_vision = supports.vision == true,
      },
    }
end

---@class agentsdk.CopilotModels.GetOpts
---@field base string The API base URL
---@field headers table The adapter's headers
---@field token agentsdk.CopilotToken

---Fetch the models the user's plan serves, cached until the token changes
---@async
---@param opts agentsdk.CopilotModels.GetOpts
---@return table<string, agentsdk.CopilotModel>|nil models, string|nil err
function M.get(opts)
  local base, headers, token = opts.base, opts.headers, opts.token
  return lock:with(function()
    if M.cache.token == token.token and M.cache.models then
      return M.cache.models
    end

    headers = vim.deepcopy(headers or {})
    headers.Authorization = "Bearer " .. token.token
    headers["X-Github-Api-Version"] = M.API_VERSION
    local client = require("agentsdk.http").Client.new({
      adapter = { name = "copilot", env_replaced = {}, headers = headers },
    })
    local response, err = client:get(base .. "/models")
    if not response then
      return nil, err
    end
    if type(response.status) ~= "number" or response.status < 200 or response.status >= 300 then
      return nil, ("%s error"):format(tostring(response.status))
    end
    local ok, json = pcall(vim.json.decode, response.body or "", { luanil = { object = true } })
    if not ok or type(json) ~= "table" or type(json.data) ~= "table" then
      return nil, "couldn't read the models response"
    end

    local models = {}
    for _, entry in ipairs(json.data) do
      local id, model = transform(entry)
      if id then
        models[id] = model
      end
    end
    models.auto = models.auto or vim.deepcopy(M.AUTO)
    log.debug("copilot: fetched models", vim.tbl_count(models))

    M.cache = { token = token.token, models = models }
    return models
  end)
end

return M
