--=============================================================================
-- Sends one HTTP request with curl, and owns the temporary files curl reads it from
--=============================================================================
local Curl = require("agentsdk.utils.curl")

local async = require("agentsdk.utils.async")

---@class agentsdk.HTTPResponse
---@field body string
---@field headers string[]
---@field status number

---@class agentsdk.HTTPSendOpts
---@field body? string
---@field headers string One `name: value` per line
---@field on_line? fun(line: string) Called with each line as it arrives, outside the task
---@field raw string[] Extra curl arguments
---@field schedule fun(func: function)
---@field start_curl fun(request: table): { shutdown: fun() }
---@field url string

local M = {}

---Run curl and wait for its response, stopping it if the task is closed
---@async
---@param opts agentsdk.HTTPSendOpts
---@param paths { body?: string, headers: string }
---@return agentsdk.HTTPResponse|nil response, table|nil err
local function run_curl(opts, paths)
  return vim.async.await(function(finished)
    local job = opts.start_curl({
      body_file = paths.body,
      insecure = Curl.settings.allow_insecure,
      method = opts.body and "POST" or "GET",
      proxy = Curl.settings.proxy,
      raw = vim.list_extend(vim.list_extend({}, opts.raw), { "--header", "@" .. paths.headers }),
      stream = opts.on_line,
      url = opts.url,
      callback = function(response)
        opts.schedule(function()
          finished(response, nil)
        end)
      end,
      on_error = function(err)
        opts.schedule(function()
          finished(nil, err)
        end)
      end,
    })
    return {
      close = function(_, callback)
        if job then
          pcall(job.shutdown)
        end
        if callback then
          callback()
        end
      end,
    }
  end)
end

---Send a request and wait for it to end, deleting its files however it does
---@async
---@param opts agentsdk.HTTPSendOpts
---@return agentsdk.HTTPResponse|nil response, table|nil err
function M.send(opts)
  local files = {}

  ---@async
  ---@param suffix string
  ---@param text string
  ---@return string path
  local function write_file(suffix, text)
    local path = vim.fn.tempname() .. suffix
    local writing = vim.async.run(async.write_file, { path = path, text = text }):detach()
    table.insert(files, { path = path, writing = writing })
    local ok, err = vim.async.await(writing)
    if not ok then
      error(("AgentSDK: couldn't write the request to %s: %s"):format(path, err), 0)
    end
    return path
  end

  -- Closing the task raises at its current await, so without the pcall nothing after it would run
  local ok, response, err = pcall(function()
    local body_file = opts.body and write_file(".json", opts.body) or nil
    return run_curl(opts, { body = body_file, headers = write_file(".headers", opts.headers) })
  end)

  for _, file in ipairs(files) do
    -- Runs now if the write is over. A stopped write carries on, and would create the file again
    file.writing:on_complete(function()
      async.remove({ file.path })
    end)
  end

  if not ok then
    error(response, 0)
  end
  return response, err
end

return M
