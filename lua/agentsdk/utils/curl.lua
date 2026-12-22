--=============================================================================
-- Curl - Ported from CodeCompanion's codecompanion/utils/curl.lua
--=============================================================================
local fmt = string.format

local M = {}

---The user's `http` options from setup(), read by the HTTP client for every request
---@type { allow_insecure: boolean, proxy?: string }
M.settings = { allow_insecure = false }

---@param opts? { allow_insecure?: boolean, proxy?: string }
function M.configure(opts)
  opts = opts or {}
  M.settings = { proxy = opts.proxy, allow_insecure = opts.allow_insecure == true }
end

---@class agentsdk.Curl.Request
---@field args string[]
---@field body_file? string
---@field callback? fun(response: { body: string, headers: string[], status: number })
---@field insecure? boolean Skip TLS certificate checks
---@field method string
---@field on_error? fun(err: { exit: number, message: string, stderr: string })
---@field proxy? string [protocol://]host[:port]
---@field raw? string[]
---@field stream? fun(line: string)
---@field url string

---@param request agentsdk.Curl.Request
---@return string[]
local function build_args(request)
  local args = { "curl", "-sSL", "--include", "--request", request.method }
  if request.insecure then
    table.insert(args, "--insecure")
  end
  if request.proxy then
    vim.list_extend(args, { "--proxy", request.proxy })
  end
  if request.body_file then
    vim.list_extend(args, { "--data-binary", "@" .. request.body_file })
  end
  vim.list_extend(args, request.raw or {})
  table.insert(args, request.url)
  return args
end

---Read curl's output, keeping only its last response
---@param request agentsdk.Curl.Request
---@return { read: fun(_, chunk?: string), response: fun(): { body: string, headers: string[], status: number } }
local function response_reader(request)
  -- `--include` puts each response's headers before its body, and curl writes every attempt when it
  -- retries, so a new status line means the output so far was a failed attempt
  local status, headers, body = 0, {}, {}
  local in_headers, partial = false, ""

  ---@param line string
  ---@return boolean is_body
  local function read_line(line)
    -- A body without a final newline runs straight into the next status line
    local code = not in_headers and line:match("HTTP/[%d.]+ (%d%d%d)[^\r]*\r$")
    if code then
      status = tonumber(code) --[[@as number]]
      headers, body = {}, {}
      in_headers = true
      return false
    end
    if in_headers then
      line = line:gsub("\r$", "")
      if line == "" then
        in_headers = false
      else
        table.insert(headers, line)
      end
      return false
    end
    table.insert(body, line)
    return true
  end

  return {
    read = function(_, chunk)
      local lines = vim.split(partial .. (chunk or ""), "\n", { plain = true })
      partial = chunk and table.remove(lines) or ""

      local streamed = {}
      for i, line in ipairs(lines) do
        local at_end = not chunk and i == #lines and line == ""
        -- An error's body goes to `callback` only, as curl may be about to retry
        if read_line(line) and status < 400 and not at_end then
          table.insert(streamed, line)
        end
      end

      if request.stream and #streamed > 0 then
        vim.schedule(function()
          for _, line in ipairs(streamed) do
            request.stream(line)
          end
        end)
      end
    end,
    response = function()
      return { status = status, headers = headers, body = table.concat(body, "\n") }
    end,
  }
end

local function report_result(request, response, result)
  if result.code ~= 0 or result.signal ~= 0 then
    local stderr = vim.trim(result.stderr or "")
    local message = stderr ~= "" and stderr or fmt("curl exited with code %d", result.code)
    if request.on_error then
      request.on_error({ message = message, stderr = stderr, exit = result.code })
    end
    return
  end
  if request.callback then
    request.callback(response)
  end
end

---@param request agentsdk.Curl.Request
---@return { args: string[], shutdown: fun() }
local function start(request)
  local reader = response_reader(request)

  local ok, process = pcall(vim.system, request.args, { stdout = reader.read }, function(result)
    vim.schedule(function()
      report_result(request, reader.response(), result)
    end)
  end)

  if not ok then
    vim.schedule(function()
      if request.on_error then
        request.on_error({ message = fmt("could not start curl: %s", process), stderr = tostring(process), exit = -1 })
      end
    end)
    return { args = request.args, shutdown = function() end }
  end

  return {
    args = request.args,
    shutdown = function()
      process:kill("sigterm")
    end,
  }
end

---@param opts table
---@return agentsdk.Curl.Request
local function build_request(opts)
  local request = vim.tbl_extend("force", { method = "GET" }, opts) --[[@as agentsdk.Curl.Request]]
  request.method = request.method:upper()
  request.args = build_args(request)
  return request
end

function M.request(opts)
  return start(build_request(opts))
end

function M.post(opts)
  return M.request(vim.tbl_extend("force", opts, { method = "POST" }))
end

return M
