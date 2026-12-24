--=============================================================================
-- Awaitable versions of the blocking calls the SDK makes. Each must run inside a vim.async task
--=============================================================================
local M = {}

---Await a libuv-style function and resume on the main loop
---@param opts { args: any[], func: function }
---@return any ...
function M.uv(opts)
  local args = vim.list_extend({}, opts.args)
  return vim.async.await(function(done)
    -- libuv takes its callback last
    table.insert(args, vim.schedule_wrap(done))
    opts.func(unpack(args))
  end)
end

---Run a command without blocking Neovim, killing it if the task is closed
---@param opts { cmd: string[], text?: boolean, timeout?: integer }
---@return vim.SystemCompleted
function M.system(opts)
  return vim.async.await(function(done)
    local resume = vim.schedule_wrap(done)
    local ok, process = pcall(vim.system, opts.cmd, { text = opts.text, timeout = opts.timeout }, resume)
    if not ok then
      resume({ code = -1, signal = 0, stdout = "", stderr = tostring(process) })
      return
    end
    return {
      close = function(_, callback)
        process:kill("sigterm")
        if callback then
          callback()
        end
      end,
    }
  end)
end

---Run `func` in a child task and give up on it after `ms`
---@param opts { func: (async fun(): any), ms: integer }
---@return boolean ok, any ... The results, or false and "timeout"
function M.timeout(opts)
  local func, ms = opts.func, opts.ms
  local results = { pcall(vim.async.timeout, ms, vim.async.run(func)) }
  -- vim.async.timeout resumes inside its timer's callback, where vim.fn can't be called
  vim.async.await(1, vim.schedule)
  if not results[1] then
    -- Re-raises if it was this task being closed, not the deadline
    vim.async.checkpoint()
    if results[2] == "timeout" then
      return false, "timeout"
    end
    error(results[2], 0)
  end
  return unpack(results, 1, table.maxn(results))
end

---Run `func` to the end, even if the task waiting for it is closed
---@async
---@param func async fun(): any
---@return any ...
local function run_to_end(func)
  return vim.async.await(vim.async.run(func):detach())
end

---@param path string
---@return string|nil text, string|nil err
function M.read_file(path)
  -- Stopping partway would leave the file open
  return run_to_end(function()
    local err, fd = M.uv({ args = { path, "r", 438 }, func = vim.uv.fs_open })
    if not fd then
      return nil, err
    end
    local stat_err, stat = M.uv({ args = { fd }, func = vim.uv.fs_fstat })
    local read_err, text
    if stat then
      read_err, text = M.uv({ args = { fd, stat.size, 0 }, func = vim.uv.fs_read })
    end
    M.uv({ args = { fd }, func = vim.uv.fs_close })
    if not text then
      return nil, stat_err or read_err
    end
    return text
  end)
end

---Write a file only the user can read, as request files hold API keys
---@param opts { path: string, text: string }
---@return boolean ok, string|nil err
function M.write_file(opts)
  local path, text = opts.path, opts.text
  -- Stopping partway would leave the file open
  return run_to_end(function()
    local err, fd = M.uv({ args = { path, "w", 384 }, func = vim.uv.fs_open })
    if not fd then
      return false, err
    end
    local write_err, written = M.uv({ args = { fd, text, 0 }, func = vim.uv.fs_write })
    M.uv({ args = { fd }, func = vim.uv.fs_close })
    -- A disk that fills up partway through gives a short write, not an error
    if not write_err and written ~= #text then
      write_err = ("only %d of %d bytes were written"):format(written, #text)
    end
    return write_err == nil, write_err
  end)
end

---Delete files in the background
---@param paths string[]
function M.remove(paths)
  for _, path in ipairs(paths) do
    vim.uv.fs_unlink(path, function() end)
  end
end

return M
