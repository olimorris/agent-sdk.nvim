--=============================================================================
-- HTTP Client - Ported from CodeCompanion's codecompanion/http.lua
--=============================================================================
local Curl = require("agentsdk.utils.curl")

local adapter_utils = require("agentsdk.adapters.utils")
local adapters = require("agentsdk.adapters.http")
local async = require("agentsdk.utils.async")
local log = require("agentsdk.log")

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

---@async
---@param suffix string
---@param text string
---@return string path
local function write_temp_file(suffix, text)
  local path = vim.fn.tempname() .. suffix
  local writing = vim.async.run(async.write_file, { path = path, text = text }):detach()
  local finished, ok, err = pcall(vim.async.await, writing)
  if not finished or not ok then
    -- A stopped write still runs to the end, and what it wrote can hold a credential
    writing:on_complete(function()
      async.remove({ path })
    end)
  end
  if not finished then
    error(ok, 0)
  end
  if not ok then
    error(("AgentSDK: couldn't write the request to %s: %s"):format(path, err), 0)
  end
  return path
end

---@param headers table
---@return string
local function format_headers(headers)
  local lines = {}
  for k, v in pairs(headers) do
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

---@async
---@param self agentsdk.HTTPClient
---@return agentsdk.HTTPAdapter|nil adapter, string|nil err
local function prepare_adapter(self)
  local adapter = vim.deepcopy(self.adapter)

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

---Build the curl args every request shares, plus the adapter's headers file
---@async
---@param opts { adapter: agentsdk.HTTPAdapter, stream?: boolean }
---@return table raw, string headers_file
function Client.build_curl_args(opts)
  local adapter = opts.adapter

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

  if opts.stream then
    table.insert(raw, "--tcp-nodelay")
    table.insert(raw, "--no-buffer")
  end

  if adapter.raw then
    vim.list_extend(raw, adapter_utils.set_env_vars({ adapter = adapter, object = adapter.raw }))
  end

  local headers_file = write_temp_file(
    ".headers",
    format_headers(adapter_utils.set_env_vars({ adapter = adapter, object = adapter.headers }))
  )
  vim.list_extend(raw, { "--header", "@" .. headers_file })

  return raw, headers_file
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

---@class agentsdk.HTTPAdapter.RequestActions
---@field callback fun(err: table?, data: string|table|nil, adapter: agentsdk.HTTPAdapter?) Per streamed line
---@field done? fun() Runs when the request is complete

---Send an HTTP request and wait for it to end
---@async
---@param opts { actions: agentsdk.HTTPAdapter.RequestActions, payload: agentsdk.HTTPPayload }
function Client:request(opts)
  local actions, payload = opts.actions, opts.payload
  -- Make a copy of the adapter to ensure that we replace variables in every request
  local adapter, err = prepare_adapter(self)
  if not adapter then
    actions.callback({ message = err }, nil, nil)
    return
  end

  local body = self.methods.encode(Client.merge_body({ adapter = adapter, payload = payload }))
  local url = adapter_utils.set_env_vars({ adapter = adapter, object = adapter.url })
  -- Never log the headers, env, or filled-in URL or parameters: they hold the user's credentials
  log.debug("http request", adapter.name, adapter.url)
  if vim.log.get_level(log) <= vim.log.levels.TRACE then
    log.trace("http body", Client.mask_credentials({ adapter = adapter, body = body }))
  end
  local body_file = write_temp_file(".json", body)
  local built, raw, headers_file =
    pcall(Client.build_curl_args, { adapter = adapter, stream = adapter.opts and adapter.opts.stream })
  if not built then
    -- The reply was stopped, or the headers couldn't be written, so curl never gets the body
    async.remove({ body_file })
    error(raw, 0)
  end
  local temp_files = { body_file, headers_file }

  -- Capture streaming errors for use in final callback
  local stream_error_body = nil

  vim.async.await(function(finished)
    local request_opts = {
      body_file = body_file,
      raw = raw,
      url = url,
      proxy = Curl.settings.proxy,
      insecure = Curl.settings.allow_insecure,
      callback = function(data)
        self.methods.schedule(function()
          if not adapter.opts.stream and data and data ~= "" then
            actions.callback(nil, data, adapter)
          end

          adapters.call_handler({ adapter = adapter, args = { data = data }, name = "on_exit" })

          if actions.done then
            actions.done()
          end

          if data and data.status and data.status >= 400 then
            if is_auth_failure(data.status) then
              adapter_utils.clear_cached_cmds(adapter)
            end
            actions.callback({ message = string.format([[%d error: ]], data.status), stderr = data }, nil, adapter)
          elseif stream_error_body then
            actions.callback({ message = "Request failed", stderr = stream_error_body }, nil, adapter)
          end

          async.remove(temp_files)
          finished()
        end)
      end,
      on_error = function(curl_err)
        self.methods.schedule(function()
          actions.callback(curl_err, nil, adapter)
          async.remove(temp_files)
          finished()
        end)
      end,
    }

    if adapter.opts and adapter.opts.stream then
      -- This will be called multiple times until the stream is finished
      request_opts.stream = function(data)
        if data and data ~= "" then
          local cleaned = adapter_utils.clean_streamed_data(data)
          if cleaned:match('^%s*{"error"') or cleaned:match('^%s*{"type"%s*:%s*"error"') then
            stream_error_body = cleaned
            return
          end
        end
        actions.callback(nil, data, adapter)
      end
    end

    local job = self.methods.post(request_opts)
    -- Closing the task stops the request
    return {
      close = function(_, callback)
        if job then
          pcall(job.shutdown)
        end
        async.remove(temp_files)
        if callback then
          callback()
        end
      end,
    }
  end)
end

---Send a GET with the adapter's headers and wait for the whole response
---@async
---@param url string
---@return { body: string, status: number }|nil response, string|nil err
function Client:get(url)
  local adapter = self.adapter
  local raw, headers_file = Client.build_curl_args({ adapter = adapter })
  -- The caller may have filled in `url`, so log the adapter's own. One without a `url` has nothing to fill in
  log.debug("http get", adapter.name, adapter.url or url)

  return vim.async.await(function(finished)
    local job = self.methods.get({
      method = "GET",
      url = url,
      raw = raw,
      proxy = Curl.settings.proxy,
      insecure = Curl.settings.allow_insecure,
      callback = function(response)
        self.methods.schedule(function()
          async.remove({ headers_file })
          finished(response, nil)
        end)
      end,
      on_error = function(err)
        self.methods.schedule(function()
          async.remove({ headers_file })
          finished(nil, err and err.message or "the request failed")
        end)
      end,
    })
    -- Closing the task stops the request
    return {
      close = function(_, callback)
        if job then
          pcall(job.shutdown)
        end
        async.remove({ headers_file })
        if callback then
          callback()
        end
      end,
    }
  end)
end

--=============================================================================
-- The SDK's side: turn the client into the events a session handles
--=============================================================================

local M = { Client = Client }

---Read the provider's message from an error body, or use the client's
---@param err table
---@return string
local function error_message(err)
  local body = type(err.stderr) == "table" and err.stderr.body or (err.stderr ~= err.message and err.stderr or nil)
  local ok, json = pcall(vim.json.decode, body or "")
  if ok and type(json) == "table" and type(json.error) == "table" then
    local message = json.error.message or "Unknown error"
    return json.error.type and (json.error.type .. ": " .. message) or message
  end
  if type(body) == "string" and vim.trim(body) ~= "" then
    return vim.trim(err.message or "") .. vim.trim(body)
  end
  return err.message or "Unknown error"
end

---Read an error body with the adapter's parse_chat, for its own message
---@param adapter agentsdk.HTTPAdapter
---@param err table
---@return string|nil
local function adapter_error(adapter, err)
  local body = type(err.stderr) == "table" and err.stderr.body or err.stderr
  if type(body) ~= "string" or body == "" then
    return nil
  end
  local ok, result = pcall(adapters.call_handler, { adapter = adapter, args = { data = body }, name = "parse_chat" })
  if ok and type(result) == "table" and result.status == "error" and result.output then
    return tostring(result.output)
  end
end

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

    local tools, reasoning = {}, {}
    local prepared, had_error, cancelled = nil, false, false
    local id = {}

    local client = Client.new({ adapter = resolved })
    local actions = {
      callback = function(err, data, used)
        prepared = used or prepared
        if cancelled or had_error then
          return
        end
        if err then
          had_error = true
          running[id] = nil
          -- The adapter's parse_chat can turn an error body into its own message
          local own = prepared and adapter_error(prepared, err)
          return emit({ type = "error", message = own or error_message(err) })
        end

        local total = adapters.call_handler({ adapter = prepared, args = { data = data }, name = "parse_tokens" })
        if type(total) == "number" then
          local input = prepared.temp.input_tokens or 0
          emit({
            type = "usage",
            input_tokens = input,
            output_tokens = total - input,
            -- Left nil when the provider doesn't report them
            cache_read_input_tokens = prepared.temp.cache_read_input_tokens,
            cache_creation_input_tokens = prepared.temp.cache_creation_input_tokens,
          })
        end

        local result =
          adapters.call_handler({ adapter = prepared, args = { data = data, tools = tools }, name = "parse_chat" })
        if result and result.extra and adapters.get_handler({ adapter = prepared, name = "parse_meta" }) then
          result = adapters.call_handler({ adapter = prepared, args = { data = result }, name = "parse_meta" })
        end
        if result and result.status == "error" then
          had_error = true
          running[id] = nil
          return emit({ type = "error", message = tostring(result.output or "Unknown error") })
        end
        local output = result and result.status == "success" and result.output
        if not output then
          return
        end
        if output.reasoning then
          reasoning[#reasoning + 1] = output.reasoning
          if output.reasoning.content and output.reasoning.content ~= "" then
            emit({ type = "reasoning", text = output.reasoning.content })
          end
        end
        if output.content and output.content ~= "" then
          emit({ type = "text", text = output.content })
        end
      end,

      -- Deferred a tick, as the client reports an HTTP error after `done`
      done = function()
        vim.schedule(function()
          if cancelled or had_error then
            return
          end
          running[id] = nil
          prepared = prepared or resolved
          local calls = #tools > 0
              and adapters.call_handler({ adapter = prepared, args = { tools = tools }, name = "format_calls" })
            or {}
          -- Every call is read before any is emitted, so a broken one can't fail a reply whose other tools have run
          local arguments_by_call = {}
          for index, call in ipairs(calls) do
            local arguments = call["function"].arguments
            local ok, decoded = pcall(vim.json.decode, arguments ~= "" and arguments or "{}")
            if not ok then
              had_error = true
              return emit({
                type = "error",
                message = ("Could not read the arguments of the tool call %s"):format(call["function"].name),
              })
            end
            arguments_by_call[index] = decoded
          end
          for index, call in ipairs(calls) do
            -- `_data` is the adapter's own, e.g. Gemini's signature. The session keeps it for history only
            emit({
              type = "tool_call",
              id = call.id,
              name = call["function"].name,
              arguments = arguments_by_call[index],
              _data = call._data,
            })
          end
          local formed = #reasoning > 0
            and adapters.call_handler({ adapter = prepared, args = { data = reasoning }, name = "build_reasoning" })
          emit({ type = "done", reasoning = formed or nil })
        end)
      end,
    }

    local task = vim.async.run(function()
      client:request({
        actions = actions,
        payload = {
          messages = messages,
          tools = request.tools and #request.tools > 0 and request.tools or nil,
          session_id = session_id,
        },
      })
    end)
    -- A Lua error inside the request would otherwise end the task without a word to the plugin
    task:on_complete(function(err)
      if err and not cancelled and not had_error then
        had_error = true
        running[id] = nil
        emit({ type = "error", message = "AgentSDK: " .. tostring(err) })
      end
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
