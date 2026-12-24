--=============================================================================
-- HTTP Client - Based on CodeCompanion's codecompanion/http.lua, but split in two: sender.lua sends a request
-- and response_reader.lua turns its response into events
--=============================================================================
local Curl = require("agentsdk.utils.curl")

local adapter_utils = require("agentsdk.adapters.utils")
local adapters = require("agentsdk.adapters.http")
local log = require("agentsdk.log")
local response_reader = require("agentsdk.http.response_reader")
local sender = require("agentsdk.http.sender")

---@class agentsdk.HTTPPayload
---@field messages table
---@field session_id? string The connection's ID, the same for every request in one session
---@field tools? agentsdk.Tool[]

---@class agentsdk.HTTPClient
---@field adapter agentsdk.HTTPAdapter
---@field methods table
local Client = {}
Client.static = {}

Client.static.methods = {
  post = { default = Curl.post },
  get = { default = Curl.request },
  encode = { default = vim.json.encode },
  schedule = { default = vim.schedule },
}

---Fill in the adapter's headers and put each on its own line
---@param adapter agentsdk.HTTPAdapter
---@return string
local function format_headers(adapter)
  local lines = {}
  for k, v in pairs(adapter_utils.set_env_vars({ adapter = adapter, object = adapter.headers })) do
    table.insert(lines, k .. ": " .. tostring(v))
  end
  return table.concat(lines, "\n")
end

---@param opts? table
---@return table
local function transform_static_methods(opts)
  local ret = {}
  for k, v in pairs(Client.static.methods) do
    if opts and opts[k] ~= nil then
      ret[k] = opts[k]
    else
      ret[k] = v.default
    end
  end
  return ret
end

---@param status? number
---@return boolean
local function is_auth_failure(status)
  return status == 401 or status == 403
end

---Run the adapter's setup handler and resolve its credentials
---@async
---@param adapter agentsdk.HTTPAdapter The request's own copy, which this changes
---@return agentsdk.HTTPAdapter|nil adapter, string|nil err
local function prepare_adapter(adapter)
  -- A setup handler can return false and a message to end the prompt with
  local ok, err = adapters.call_handler({ adapter = adapter, name = "setup" })
  if ok == false then
    return nil, type(err) == "string" and err or "the adapter's setup handler failed"
  end

  return adapter_utils.get_env_vars({ adapter = adapter })
end

---Merge the request body from the adapter handlers and payload
---@param opts { adapter: agentsdk.HTTPAdapter, payload: agentsdk.HTTPPayload }
---@return table
function Client.merge_body(opts)
  local adapter, payload = opts.adapter, opts.payload
  return vim.tbl_deep_extend(
    "keep",
    adapters.call_handler({
      adapter = adapter,
      args = {
        params = adapter_utils.set_env_vars({ adapter = adapter, object = adapter.parameters }),
        messages = payload.messages,
      },
      name = "build_parameters",
    }) or {},
    adapters.call_handler({ adapter = adapter, args = { messages = payload.messages }, name = "build_messages" }) or {},
    payload.tools
        and adapters.call_handler({ adapter = adapter, args = { tools = payload.tools }, name = "build_tools" })
      or {},
    adapter.body and adapter.body or {},
    adapters.call_handler({ adapter = adapter, args = { payload = payload }, name = "build_body" }) or {}
  )
end

---Replace each credential in an encoded body with its `${name}`
---@param opts { adapter: agentsdk.HTTPAdapter, body: string }
---@return string
function Client.mask_credentials(opts)
  local body, values = opts.body, opts.adapter.env_replaced
  local names = vim.tbl_filter(function(name)
    return type(values[name]) == "string" and values[name] ~= ""
  end, vim.tbl_keys(values))
  -- Longest first, as one value can contain another
  table.sort(names, function(a, b)
    return #values[a] > #values[b]
  end)

  for _, name in ipairs(names) do
    -- The body holds the value as JSON escapes it, so match that without its surrounding quotes
    local escaped = vim.json.encode(values[name]):sub(2, -2)
    body = body:gsub(vim.pesc(escaped), function()
      return "${" .. name .. "}"
    end)
  end
  return body
end

---Build the curl args every request shares
---@param adapter agentsdk.HTTPAdapter
---@param stream? boolean
---@return string[]
local function build_curl_args(adapter, stream)
  local raw = {
    "--retry",
    "3",
    "--retry-delay",
    "1",
    "--keepalive-time",
    "60",
    "--connect-timeout",
    "10",
  }

  if stream then
    table.insert(raw, "--tcp-nodelay")
    table.insert(raw, "--no-buffer")
  end

  if adapter.raw then
    vim.list_extend(raw, adapter_utils.set_env_vars({ adapter = adapter, object = adapter.raw }))
  end

  return raw
end

---@param args { adapter: agentsdk.HTTPAdapter, opts?: table }
---@return agentsdk.HTTPClient
function Client.new(args)
  args = args or {}
  return setmetatable({
    adapter = args.adapter,
    methods = transform_static_methods(args.opts),
  }, { __index = Client })
end

---POST the payload with the prepared adapter and wait for the response
---@async
---@param opts { on_line: fun(line: string), payload: agentsdk.HTTPPayload }
---@return agentsdk.HTTPResponse|nil response, table|nil err
function Client:request(opts)
  local adapter = self.adapter
  local stream = adapter.opts.stream

  local body = self.methods.encode(Client.merge_body({ adapter = adapter, payload = opts.payload }))
  local url = adapter_utils.set_env_vars({ adapter = adapter, object = adapter.url })
  -- Never log the headers, env, or filled-in URL or parameters: they hold the user's credentials
  log.debug("http request", adapter.name, adapter.url)
  if vim.log.get_level(log) <= vim.log.levels.TRACE then
    log.trace("http body", Client.mask_credentials({ adapter = adapter, body = body }))
  end

  local response, err = sender.send({
    body = body,
    headers = format_headers(adapter),
    on_line = stream and opts.on_line or nil,
    raw = build_curl_args(adapter, stream),
    schedule = self.methods.schedule,
    start_curl = self.methods.post,
    url = url,
  })
  if response and is_auth_failure(response.status) then
    adapter_utils.clear_cached_cmds(adapter)
  end
  return response, err
end

---Send a GET with the adapter's headers and wait for the whole response
---@async
---@param url string
---@return { body: string, status: number }|nil response, string|nil err
function Client:get(url)
  local adapter = self.adapter
  -- The caller may have filled in `url`, so log the adapter's own. One without a `url` has nothing to fill in
  log.debug("http get", adapter.name, adapter.url or url)

  local response, err = sender.send({
    headers = format_headers(adapter),
    raw = build_curl_args(adapter),
    schedule = self.methods.schedule,
    start_curl = self.methods.get,
    url = url,
  })
  if not response then
    return nil, err and err.message or "the request failed"
  end
  return response
end

--=============================================================================
-- The SDK's side: turn the client into the events a session handles
--=============================================================================

local M = { Client = Client }

---Apply the session's model and settings to a copy of the adapter
---@param adapter agentsdk.HTTPAdapter
---@param request agentsdk.Request
---@return agentsdk.HTTPAdapter
local function resolve(adapter, request)
  local resolved = vim.deepcopy(adapter)
  resolved.opts = resolved.opts or {}
  resolved.opts.stream = request.stream ~= false
  resolved.parameters = resolved.parameters or {}
  resolved.temp = resolved.temp or {}
  resolved = adapters.map_schema_to_params({ adapter = resolved })
  resolved.parameters.model = request.model or resolved.parameters.model or resolved.model
  resolved.parameters.thought_level = request.thought_level or resolved.parameters.thought_level
  return resolved
end

---Replace the adapter's model list with the models its endpoint serves
---@param adapter agentsdk.HTTPAdapter|agentsdk.Adapter
---@param on_fetched fun() Called once the list is replaced
---@return table task
local function fetch_models(adapter, on_fetched)
  -- Any failure leaves the static list in place and only reaches the debug log
  return vim.async.run(function()
    local prepared, err = adapter_utils.get_env_vars({ adapter = vim.deepcopy(adapter) })
    if not prepared then
      return log.debug("models fetch skipped", adapter.name, err)
    end
    local ids, fetch_err = adapters.call_handler({ adapter = prepared, name = "fetch_models" })
    if type(ids) ~= "table" or #ids == 0 then
      return log.debug("models fetch failed", adapter.name, fetch_err or "no models")
    end
    ids = vim.deepcopy(ids)
    table.sort(ids)
    if type(adapter.capabilities) == "table" then
      adapter.capabilities.models = ids
      -- Outside this task, or one the plugin's handler starts would belong to it
      vim.async.await(function(callback)
        vim.schedule(function()
          on_fetched()
          callback()
        end)
      end)
    end
  end)
end

---List the settings a plugin can change, with what the next prompt will use
---@param adapter agentsdk.HTTPAdapter|agentsdk.Adapter
---@param settings { model: string?, thought_level: string? } The session's own
---@return agentsdk.Option[]
local function list_options(adapter, settings)
  local resolved = resolve(adapter, settings)
  local models = type(resolved.models) == "table" and resolved.models or {}
  local known = resolved.capabilities and resolved.capabilities.models or vim.tbl_keys(models)
  local list = {
    {
      id = "model",
      name = "Model",
      value = adapter_utils.model(resolved),
      choices = vim.tbl_map(function(id)
        return { value = id, name = vim.tbl_get(models, id, "formatted_name") or id }
      end, known),
    },
  }

  local levels = resolved.thought_levels
  local reasons = vim.tbl_get(adapter_utils.model_choice(resolved) or {}, "opts", "can_reason") == true
  if reasons and type(levels) == "table" and #levels > 0 then
    table.insert(list, {
      id = "thought_level",
      name = "Thought level",
      value = resolved.parameters.thought_level or "default",
      choices = vim.tbl_map(function(level)
        return { value = level, name = level }
      end, levels),
    })
  end
  return list
end

local connections = 0

---Make an ID that no other connection in this or any other Neovim shares
---@return string
local function new_session_id()
  connections = connections + 1
  return ("%x-%x-%x-%x"):format(vim.uv.os_getpid(), vim.uv.hrtime(), connections, math.random(0, 0x7fffffff))
end

---Connect a session to an HTTP adapter
---@param opts agentsdk.ConnectOpts
---@return agentsdk.Connection
function M.connect(opts)
  local adapter = opts.adapter --[[@as agentsdk.HTTPAdapter]]
  local session_id = new_session_id()
  local running = {}
  local connection = {}
  local closed = false
  local models_task

  ---Fetch the models once, however many requests the connection sends
  local function start_models_fetch()
    if models_task or not adapters.get_handler({ adapter = adapter, name = "fetch_models" }) then
      return
    end
    -- Detached, as the connection owns it and not whichever task asked first
    models_task = fetch_models(adapter, function()
      if opts.on_options then
        opts.on_options()
      end
    end):detach()
    models_task:on_complete(function(err)
      if err then
        log.debug("models fetch failed", adapter.name, tostring(err))
      end
    end)
  end

  ---Fetch the models and wait for them, as HTTP has nothing else to connect
  ---@async
  ---@return boolean ok, string|nil err
  function connection:open()
    start_models_fetch()
    if models_task then
      vim.async.await(function(callback)
        models_task:on_complete(function()
          callback()
        end)
      end)
    end
    if closed then
      return false, "AgentSDK: the connection was closed"
    end
    return true
  end

  ---@param settings { model: string?, thought_level: string? } The session's own
  ---@return agentsdk.Option[]
  function connection:options(settings)
    return list_options(adapter, settings)
  end

  function connection:request(request_opts)
    local emit, request = request_opts.emit, request_opts.request
    start_models_fetch()

    local resolved = resolve(adapter, request)
    local messages = vim.deepcopy(request.messages or {})
    if request.system_prompt then
      table.insert(messages, 1, { role = "system", content = request.system_prompt })
    end
    messages = adapters.map_roles({ messages = messages, roles = resolved.roles or {} })

    local payload = {
      messages = messages,
      tools = request.tools and #request.tools > 0 and request.tools or nil,
      session_id = session_id,
    }

    local cancelled = false
    local id = {}

    local function emit_unless_cancelled(event)
      if not cancelled then
        emit(event)
      end
    end

    local reader
    local task = vim.async.run(function()
      local prepared, err = prepare_adapter(resolved)
      if not prepared then
        return nil, { message = err }
      end
      reader = response_reader.new({ adapter = prepared, emit = emit_unless_cancelled })
      return Client.new({ adapter = prepared }):request({
        payload = payload,
        on_line = function(line)
          if not cancelled then
            reader:read_line(line)
          end
        end,
      })
    end)
    -- Runs once the task is over, so a task that a plugin's handler starts doesn't belong to it
    task:on_complete(function(crash, response, err)
      running[id] = nil
      if cancelled then
        return
      end
      if crash then
        -- A Lua error would otherwise end the task without a word to the plugin
        response, err = nil, { message = "AgentSDK: " .. tostring(crash) }
      end
      if not reader then
        return emit({ type = "error", message = err.message })
      end
      reader:finish({ err = err, response = response })
    end)

    local function cancel()
      if cancelled then
        return
      end
      cancelled = true
      running[id] = nil
      task:close()
    end
    running[id] = cancel
    return cancel
  end

  function connection:close()
    closed = true
    for _, cancel in pairs(running) do
      cancel()
    end
    if models_task then
      pcall(models_task.close, models_task)
    end
  end

  return connection
end

return M
