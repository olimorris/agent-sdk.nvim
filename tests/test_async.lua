local async = require("agentsdk.utils.async")

local eq = MiniTest.expect.equality

local fs_close, fs_open, fs_write = vim.uv.fs_close, vim.uv.fs_open, vim.uv.fs_write

local T = MiniTest.new_set({
  hooks = {
    post_case = function()
      vim.uv.fs_close, vim.uv.fs_open, vim.uv.fs_write = fs_close, fs_open, fs_write
    end,
  },
})

---Close a task as it opens a file, and list the files it opened and closed
---@param func async fun()
---@return { closed: integer[], opened: integer[] }
local function stop_while_opening(func)
  local files = { closed = {}, opened = {} }
  vim.uv.fs_open = function(path, flags, mode, callback)
    return fs_open(path, flags, mode, function(err, fd)
      table.insert(files.opened, fd)
      callback(err, fd)
    end)
  end
  vim.uv.fs_close = function(fd, callback)
    table.insert(files.closed, fd)
    return fs_close(fd, callback)
  end
  vim.async.run(func):close()
  vim.wait(1000, function()
    return #files.closed > 0
  end)
  return files
end

T["read_file closes the file when its task is stopped"] = function()
  local path = vim.fn.tempname()
  vim.fn.writefile({ "text" }, path)
  local files = stop_while_opening(function()
    async.read_file(path)
  end)
  eq(#files.opened, 1)
  eq(files.closed, files.opened)
end

T["write_file closes the file when its task is stopped"] = function()
  local files = stop_while_opening(function()
    async.write_file({ path = vim.fn.tempname(), text = "text" })
  end)
  eq(#files.opened, 1)
  eq(files.closed, files.opened)
end

T["write_file fails when only part of the text is written"] = function()
  vim.uv.fs_write = function(fd, text, offset, callback)
    return fs_write(fd, text:sub(1, 3), offset, callback)
  end
  local ok, err = vim.async
    .run(function()
      return async.write_file({ path = vim.fn.tempname(), text = "secret" })
    end)
    :wait(1000)
  eq(ok, false)
  eq(err, "only 3 of 6 bytes were written")
end

return T
