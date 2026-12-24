local async = require("agentsdk.utils.async")

local M = {}

---Filter a message down to the allowed keys, returning a new table
---@param params { allowed_words: string[], message: table }
---@return table
function M.filter_out_messages(params)
  local message = params.message
  local allowed = params.allowed_words
  local filtered_message = {}

  for key, value in pairs(message) do
    if vim.tbl_contains(allowed, key) then
      filtered_message[key] = value
    end
  end

  return filtered_message
end

---@class agentsdk.MergeMessagesOpts
---@field allowed_keys? table Additional keys to preserve beyond role and content
---@field ignored_roles? table Roles that should not be merged even if consecutive
---@field messages table

---Merge consecutive messages with the same role, together
---@param opts agentsdk.MergeMessagesOpts
---@return table
function M.merge_messages(opts)
  local allowed_keys, ignored_roles, messages = opts.allowed_keys, opts.ignored_roles, opts.messages
  allowed_keys = allowed_keys or { "tools" }
  ignored_roles = ignored_roles or { "tool" }

  local no_merge = {}
  for _, role in ipairs(ignored_roles) do
    no_merge[role] = true
  end

  return vim.iter(messages):fold({}, function(acc, msg)
    local last = acc[#acc]
    if last and last.role == msg.role and not no_merge[msg.role] then
      local a, b = last.content, msg.content
      if type(a) == "string" and type(b) == "string" then
        last.content = a .. "\n\n" .. b
      elseif type(a) == "table" and type(b) == "table" then
        if not vim.islist(a) then
          a = { a }
        end
        if not vim.islist(b) then
          b = { b }
        end
        for _, item in ipairs(b) do
          table.insert(a, item)
        end
        last.content = a
      else
        local list = {}
        if type(a) == "table" then
          vim.list_extend(list, a)
        else
          table.insert(list, a)
        end
        if type(b) == "table" then
          vim.list_extend(list, b)
        else
          table.insert(list, b)
        end
        last.content = list
      end

      for _, key in ipairs(allowed_keys) do
        if msg[key] then
          last[key] = msg[key]
        end
      end
    else
      local new_entry = { role = msg.role, content = msg.content }
      for _, key in ipairs(allowed_keys) do
        if msg[key] then
          new_entry[key] = msg[key]
        end
      end
      table.insert(acc, new_entry)
    end
    return acc
  end)
end

---Strip the SSE prefix from a streamed line, e.g. `data: { "id": 12345 }`
---@param data string | { body: string }
---@return string
function M.clean_streamed_data(data)
  if type(data) == "table" then
    return data.body
  end
  local find_json_start = string.find(data, "{") or 1
  return string.sub(data, find_json_start)
end

---@param var string
---@return boolean
local function is_cmd(var)
  return var:match("^cmd:") ~= nil
end

---@param var string
---@return boolean
local function is_file(var)
  return var:match("^file:") ~= nil
end

---@param var string
---@return string|nil, string|nil
local function read_file(var)
  local path = vim.fs.normalize(var:sub(6))
  local content = async.read_file(path)
  if not content then
    return nil, ("AgentSDK: could not read the file %s"):format(path)
  end
  return (content:gsub("%s+$", ""))
end

local cmd_cache = {}
local cmd_running = {}

---Run a `cmd:` env value, reusing the output of an earlier successful run
---@param opts { timeout: number, var: string }
---@return string|nil, string|nil
local function run_cmd(opts)
  -- The command runs in the working directory, so the same command can give another project's value
  local cwd = vim.uv.cwd() or ""
  local cached = cmd_cache[opts.var]
  if cached and cached[cwd] then
    return cached[cwd]
  end

  -- Two prompts that start together share one run, so a password manager asks once
  local key = opts.var .. "\0" .. cwd
  if not cmd_running[key] then
    cmd_running[key] = vim
      .async
      .run(function()
        local cmd = opts.var:sub(5)
        local result =
          async.system({ cmd = { vim.o.shell, vim.o.shellcmdflag, cmd }, text = true, timeout = opts.timeout })
        local output = (result.stdout or ""):gsub("%s+$", "")
        -- vim.system reports a command it killed for running too long with code 124
        if result.code == 124 then
          return nil, ("AgentSDK: the command `%s` timed out after %g seconds"):format(cmd, opts.timeout / 1000)
        end
        if result.code ~= 0 or output == "" then
          local detail = vim.trim(result.stderr or "")
          return nil, ("AgentSDK: the command `%s` failed%s"):format(cmd, detail ~= "" and ": " .. detail or "")
        end
        cmd_cache[opts.var] = cmd_cache[opts.var] or {}
        cmd_cache[opts.var][cwd] = output
        return output
      end)
      -- Detached, so closing the prompt that started it doesn't cancel the others waiting on it
      :detach()
    -- Cleared by the run itself, as every caller waiting on it can be closed first
    cmd_running[key]:on_complete(function()
      cmd_running[key] = nil
    end)
  end
  return vim.async.await(cmd_running[key])
end

---Drop the cached output of `cmd:` env values, so the next request reruns them
---@param adapter? table
function M.clear_cached_cmds(adapter)
  if not adapter then
    cmd_cache = {}
    return
  end

  for _, value in pairs(adapter.env or {}) do
    if type(value) == "string" and is_cmd(value) then
      cmd_cache[value] = nil
    end
  end
end

---@param adapter table
---@param opts { var: string }
---@return any
local function get_schema(adapter, opts)
  local node = adapter
  for key in opts.var:gmatch("[^%.]+") do
    if type(node) ~= "table" then
      return nil
    end
    node = node[key]
    if node == nil then
      return nil
    end
  end
  return node
end

---Replace a variable with its value e.g. "${var}" -> "value"
---@param adapter table
---@param opts { str: string }
---@return string
local function replace_var(adapter, opts)
  local str = opts.str
  if type(str) ~= "string" then
    return str
  end

  local result = str:gsub("${(.-)}", function(var)
    return adapter.env_replaced[var]
  end)

  return result
end

---Resolve the adapter's env into `adapter.env_replaced`
---@async
---@param opts { adapter: table, timeout?: number }
---@return table|nil adapter, string|nil err
function M.get_env_vars(opts)
  local adapter = opts.adapter
  adapter.env_replaced = {}

  for k, v in pairs(adapter.env or {}) do
    local value, err
    if v == "" then
      -- As a schema path, an empty string would resolve to the adapter itself
      value = v
    elseif type(v) == "string" and is_cmd(v) then
      value, err = run_cmd({ var = v, timeout = opts.timeout or 30000 })
    elseif type(v) == "string" and is_file(v) then
      value, err = read_file(v)
    elseif type(v) == "string" and os.getenv(v) then
      value = os.getenv(v)
    elseif type(v) == "function" then
      value = v(adapter)
    else
      value = get_schema(adapter, { var = v })
      if value == nil then
        value = v
      end
    end
    if err then
      return nil, err
    end
    adapter.env_replaced[k] = value
  end

  return adapter
end

---Set env vars in a given object in the adapter
---@param opts { adapter: table, object: string|table }
---@return string|table|nil
function M.set_env_vars(opts)
  local adapter, object = opts.adapter, opts.object
  local obj_copy = vim.deepcopy(object)

  if type(obj_copy) == "string" then
    return replace_var(adapter, { str = obj_copy })
  elseif type(obj_copy) == "table" then
    local replaced = {}
    for k, v in pairs(obj_copy) do
      if type(v) == "string" then
        replaced[k] = replace_var(adapter, { str = v })
      elseif type(v) == "function" then
        replaced[k] = replace_var(adapter, { str = v(adapter) })
      else
        replaced[k] = v
      end
    end
    return replaced
  end
end

---Set env vars in every string of a value, however deeply nested
---@param opts { adapter: table, object: any }
---@return any
function M.set_nested_env_vars(opts)
  local adapter, object = opts.adapter, opts.object
  if type(object) == "string" then
    return replace_var(adapter, { str = object })
  elseif type(object) ~= "table" then
    return object
  end

  local replaced = {}
  for k, v in pairs(object) do
    replaced[k] = M.set_nested_env_vars({ adapter = adapter, object = v })
  end
  -- vim.empty_dict() is a metatable, and without it an empty object is sent as a list
  return setmetatable(replaced, getmetatable(object))
end

---Get the id that pairs a tool call with its result
---@param tool_call table
---@return string|nil
function M.pairing_id(tool_call)
  return tool_call.call_id or tool_call.id
end

---The model the request will use
---@param adapter table
---@return string|nil
function M.model(adapter)
  local model = adapter.parameters and adapter.parameters.model or adapter.model
  return type(model) == "string" and model or nil
end

---The model's entry in the adapter's `models`
---@param adapter table
---@return agentsdk.Model|nil
function M.model_choice(adapter)
  if type(adapter.models) ~= "table" then
    return nil
  end
  return adapter.models[M.model(adapter)]
end

return M
