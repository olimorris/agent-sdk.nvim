--=============================================================================
-- Run a child process and speak JSON-RPC over its stdio
--=============================================================================
local async = require("agentsdk.utils.async")

---@class agentsdk.JsonRpc.Failure Why a request has no result
---@field message? string What the process's owner said, when `reason` is "stopped"
---@field reason "error_reply"|"not_running"|"stopped"|"timeout"
---@field reply? table The error the process sent, when `reason` is "error_reply"

---@class agentsdk.JsonRpc.Exit
---@field code number
---@field last_stderr string The last line the process wrote to stderr

---@class agentsdk.JsonRpc.Log
---@field received fun(message: table)
---@field sent fun(message: table)
---@field stderr fun(data: string)
---@field unreadable fun(line: string)

---@class agentsdk.JsonRpc.ProcessArgs
---@field decode? table Options for `vim.json.decode`
---@field exit_timeout? integer How long `stop` waits after closing stdin, in ms. Without it, SIGTERM is sent at once
---@field log agentsdk.JsonRpc.Log
---@field on_cancel? fun(id: number) Called when a request times out or its task is closed
---@field on_exit fun(exit: agentsdk.JsonRpc.Exit): string Returns the message that waiting requests fail with
---@field on_message fun(message: table) Called with each request and notification from the process

---@class agentsdk.JsonRpc.Process: agentsdk.JsonRpc.ProcessArgs
---@field _handle table|nil The running process, as `vim.system` returns it
---@field _next_id number
---@field _pending table<number, fun(result: any, failure: agentsdk.JsonRpc.Failure|nil)>
local Process = {}
Process.__index = Process

---Describe a process, which `start` runs
---@param args agentsdk.JsonRpc.ProcessArgs
---@return agentsdk.JsonRpc.Process
function Process.new(args)
  return setmetatable({
    decode = args.decode or {},
    exit_timeout = args.exit_timeout,
    log = args.log,
    on_cancel = args.on_cancel,
    on_exit = args.on_exit,
    on_message = args.on_message,
    _next_id = 1,
    _pending = {},
  }, Process)
end

--=============================================================================
-- Messages
--=============================================================================

---Split what's been read into its complete lines and the start of the next one
---@param text string
---@return { lines: string[], rest: string }
function Process.split_lines(text)
  local lines = vim.split(text, "\n", { plain = true })
  local rest = table.remove(lines)
  return {
    lines = vim.tbl_filter(function(line)
      return vim.trim(line) ~= ""
    end, lines),
    rest = rest,
  }
end

---Drop every line before the last one that isn't blank
---@param text string
---@return string
function Process.keep_last_line(text)
  return text:match("^.*\n([^\n]*%S.*)$") or text
end

---Send a message, unless the process isn't running
---@param message table
---@return boolean sent
function Process:write(message)
  if not self._handle then
    return false
  end
  message.jsonrpc = "2.0"
  self.log.sent(message)
  return (pcall(self._handle.write, self._handle, vim.json.encode(message) .. "\n"))
end

---Send a request and call back with its result, or why it has none
---@param opts { callback: fun(result: any, failure: agentsdk.JsonRpc.Failure|nil), method: string, params: table }
---@return number id
function Process:send(opts)
  local id = self._next_id
  self._next_id = id + 1
  self._pending[id] = opts.callback
  if not self:write({ id = id, method = opts.method, params = opts.params }) then
    self._pending[id] = nil
    vim.schedule(function()
      opts.callback(nil, { reason = "not_running" })
    end)
  end
  return id
end

---Send a request and wait for its reply, cancelling it if the task is closed
---@async
---@param opts { method: string, params: table, timeout?: number }
---@return any result, agentsdk.JsonRpc.Failure|nil failure
function Process:request(opts)
  local function send()
    return vim.async.await(function(callback)
      local id = self:send({ callback = callback, method = opts.method, params = opts.params })
      return {
        close = function(_, closed)
          self._pending[id] = nil
          if self.on_cancel then
            self.on_cancel(id)
          end
          if closed then
            closed()
          end
        end,
      }
    end)
  end
  if not opts.timeout then
    return send()
  end

  local ok, result, failure = async.timeout({ func = send, ms = opts.timeout })
  if not ok then
    return nil, { reason = "timeout" }
  end
  return result, failure
end

---@param line string
function Process:_on_line(line)
  local ok, message = pcall(vim.json.decode, line, self.decode)
  if not ok or type(message) ~= "table" then
    return self.log.unreadable(line)
  end
  self.log.received(message)

  if message.method then
    return self.on_message(message)
  end
  local callback = message.id and self._pending[message.id]
  if callback then
    self._pending[message.id] = nil
    callback(message.result, message.error and { reason = "error_reply", reply = message.error } or nil)
  end
end

--=============================================================================
-- The process
--=============================================================================

---@return boolean
function Process:is_running()
  return self._handle ~= nil
end

---Start the process in the current directory
---@param opts { command: string[], env: table<string, string>, system?: function }
---@return boolean success, string|nil err
function Process:start(opts)
  local handle
  local stdout, stderr = "", ""
  local ok, result = pcall(
    opts.system or vim.system,
    opts.command,
    {
      cwd = vim.fn.getcwd(),
      env = opts.env,
      stdin = true,
      stderr = function(_, data)
        if data then
          -- A process can run for days, so only the line an exit reports is kept
          stderr = Process.keep_last_line(stderr .. data)
          self.log.stderr(data)
        end
      end,
      stdout = vim.schedule_wrap(function(_, data)
        -- A stopped process can still write after its replacement has started
        if not data or handle ~= self._handle then
          return
        end
        local split = Process.split_lines(stdout .. data)
        stdout = split.rest
        for _, line in ipairs(split.lines) do
          self:_on_line(line)
        end
      end),
    },
    vim.schedule_wrap(function(exit)
      -- A stopped process can exit after its replacement has started
      if handle ~= self._handle then
        return
      end
      self:_forget(function()
        return self.on_exit({ code = exit.code, last_stderr = vim.trim(stderr):match("([^\n]*)$") })
      end)
    end)
  )
  if not ok then
    return false, result
  end
  handle = result
  self._handle = handle
  return true
end

---Forget the process and fail every request waiting on it
---@param get_message fun(): string Called once the process is forgotten
function Process:_forget(get_message)
  local pending = self._pending
  self._handle, self._pending = nil, {}
  local message = get_message()
  for _, callback in pairs(pending) do
    -- One that raises mustn't leave the others waiting
    pcall(callback, nil, { message = message, reason = "stopped" })
  end
end

---Stop the process and fail every waiting request with a message
---@param message string
function Process:stop(message)
  local handle = self._handle
  if not handle then
    return
  end
  self:_forget(function()
    return message
  end)

  if not self.exit_timeout then
    -- Sends SIGTERM, then SIGKILL 2 seconds later to a process that ignores it
    return handle:close()
  end
  -- Closing stdin asks the process to exit, and only one that doesn't is killed
  pcall(handle.write, handle, nil)
  vim.defer_fn(function()
    if not handle:is_closing() then
      handle:close()
    end
  end, self.exit_timeout)
end

return Process
