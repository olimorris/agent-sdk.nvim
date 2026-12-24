--=============================================================================
-- Past sessions for HTTP adapters, as only an ACP agent keeps its own
--
-- One file per session, readable only by the user. The first line describes it
-- and the second holds its messages, so listing never reads a conversation
--=============================================================================
local async = require("agentsdk.utils.async")
local log = require("agentsdk.log")

local M = {}

local MAX_PAST_SESSIONS = 500
local MAX_TITLE = 80

-- Longer than any first line, which holds a title, a directory and a name
local HEADER_BYTES = 16384

---@class agentsdk.SavedSession
---@field adapter string
---@field cwd string
---@field id string
---@field messages table[]

---@class agentsdk.SavePlace
---@field adapter string The adapter's name
---@field cwd string
---@field id string

-- Tests replace this so nothing is written to the user's own data
---@return string
function M.root()
  return vim.fs.joinpath(vim.fn.stdpath("data"), "agentsdk", "sessions")
end

---@param opts { adapter: string, cwd: string }
---@return string
local function directory(opts)
  return vim.fs.joinpath(M.root(), vim.fn.sha256(opts.cwd .. "\n" .. opts.adapter))
end

---@param place agentsdk.SavePlace
---@return string
local function path_of(place)
  return vim.fs.joinpath(directory(place), place.id .. ".json")
end

---@return string
function M.new_id()
  return (vim.uv.random(16):gsub(".", function(byte)
    return ("%02x"):format(byte:byte())
  end))
end

---@param content string|table[]
---@return string
local function text_of(content)
  if type(content) == "string" then
    return content
  end
  local parts = {}
  for _, block in ipairs(type(content) == "table" and content or {}) do
    if block.type == "text" then
      table.insert(parts, block.text)
    end
  end
  return table.concat(parts, "\n")
end

---The first line of the first prompt
---@param messages table[]
---@return string|nil
function M.title_of(messages)
  for _, message in ipairs(messages) do
    if message.role == "user" then
      local line = vim.trim(text_of(message.content)):match("^[^\r\n]*")
      return line ~= "" and vim.fn.strcharpart(line, 0, MAX_TITLE) or nil
    end
  end
end

--=============================================================================
-- Saving
--=============================================================================

-- The newest text of each file still being written, by path
local unwritten = {}
local writing = {}
local flushes_on_exit = false

-- How long exiting can wait for the background writes, in milliseconds
local EXIT_WAIT = 500

---@param path string
---@return string
local function temp_of(path)
  return ("%s.%d.tmp"):format(path, vim.uv.os_getpid())
end

-- Neovim can exit before a background write ends
local function flush_on_exit()
  if flushes_on_exit then
    return
  end
  flushes_on_exit = true
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("agentsdk.store", { clear = true }),
    callback = M.flush,
  })
end

---Finish every write now, blocking until they're done
function M.flush()
  vim.wait(EXIT_WAIT, function()
    return next(unwritten) == nil
  end, 5)
  -- A write the wait gave up on is done again here, so its own temporary file goes
  for path, text in pairs(unwritten) do
    unwritten[path] = nil
    local temp = ("%s.%d.exit"):format(path, vim.uv.os_getpid())
    local fd = vim.uv.fs_open(temp, "w", 384)
    local written = fd and vim.uv.fs_write(fd, text, 0)
    if fd then
      vim.uv.fs_close(fd)
    end
    if written ~= #text or not vim.uv.fs_rename(temp, path) then
      log.error("couldn't save the session", path)
      vim.uv.fs_unlink(temp)
    end
    vim.uv.fs_unlink(temp_of(path))
  end
end

---@param path string
local function write(path)
  if writing[path] then
    return
  end
  writing[path] = true
  vim.async.run(function()
    while unwritten[path] do
      local text = unwritten[path]
      -- A crash partway through a write mustn't damage the last good copy
      local temp = temp_of(path)
      local ok, err = async.write_file({ path = temp, text = text })
      if unwritten[path] == text then
        if ok then
          err = async.uv({ args = { temp, path }, func = vim.uv.fs_rename })
        end
        if err then
          async.uv({ args = { temp }, func = vim.uv.fs_unlink })
        end
        if unwritten[path] == text then
          unwritten[path] = nil
        end
        if err then
          log.error("couldn't save the session", path, err)
        end
      end
    end
    writing[path] = nil
  end)
end

---Save a session in the background, replacing its last copy
---@param session agentsdk.SavedSession
function M.save(session)
  local ok, text = pcall(function()
    local header = {
      adapter = session.adapter,
      cwd = session.cwd,
      title = M.title_of(session.messages),
      updated_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      version = 1,
    }
    vim.fn.mkdir(directory(session), "p", 448)
    return vim.json.encode(header) .. "\n" .. vim.json.encode(session.messages) .. "\n"
  end)
  if not ok then
    return log.error("couldn't save the session", text)
  end
  local path = path_of(session)
  unwritten[path] = text
  flush_on_exit()
  write(path)
end

--=============================================================================
-- Listing and resuming
--=============================================================================

---@param text string
---@return table|nil
local function parse_header(text)
  local ok, header = pcall(vim.json.decode, text:match("^[^\n]*"))
  return ok and type(header) == "table" and header or nil
end

---@param path string
---@return table|nil
local function read_header(path)
  local reading = vim.async.run(function()
    local _, fd = async.uv({ args = { path, "r", 384 }, func = vim.uv.fs_open })
    if not fd then
      return nil
    end
    local _, text = async.uv({ args = { fd, HEADER_BYTES, 0 }, func = vim.uv.fs_read })
    async.uv({ args = { fd }, func = vim.uv.fs_close })
    return parse_header(text or "")
  end)
  -- Detached, as stopping partway would leave the file open
  return vim.async.await(reading:detach())
end

---List the saved sessions for the current directory, newest first
---@async
---@param adapter agentsdk.Adapter
---@return agentsdk.PastSession[]
function M.past_sessions(adapter)
  local dir = directory({ adapter = adapter.name, cwd = vim.fn.getcwd() })
  local headers = {}
  -- Before the folder is read, as a write can finish while it is
  for path, text in pairs(unwritten) do
    if vim.fs.dirname(path) == dir then
      headers[vim.fs.basename(path)] = parse_header(text)
    end
  end
  for name in vim.fs.dir(dir) do
    if name:match("^%x+%.json$") and not headers[name] then
      headers[name] = read_header(vim.fs.joinpath(dir, name))
    end
  end

  local sessions = {}
  for name, header in pairs(headers) do
    local id = name:match("^%x+")
    table.insert(sessions, { id = id, title = header.title, updated_at = header.updated_at })
  end
  table.sort(sessions, function(a, b)
    local left, right = a.updated_at or "", b.updated_at or ""
    if left == right then
      return a.id < b.id
    end
    return left > right
  end)
  return vim.list_slice(sessions, 1, MAX_PAST_SESSIONS)
end

---Emit a saved message as the events its reply had
---@param opts { emit: fun(event: table), message: table }
local function replay(opts)
  local emit, message = opts.emit, opts.message
  if message.role == "user" then
    return emit({ type = "prompt", prompt = text_of(message.content) })
  elseif message.role == "tool" then
    local tools = message.tools or {}
    return emit({
      type = "tool_update",
      id = tools.call_id,
      status = tools.is_error and "failed" or "completed",
      output = message.content,
    })
  elseif message.role ~= "llm" then
    return
  end

  local reasoning = type(message.reasoning) == "table" and message.reasoning.content
  if type(reasoning) == "string" and reasoning ~= "" then
    emit({ type = "reasoning", text = reasoning })
  end
  local text = text_of(message.content)
  if text ~= "" then
    emit({ type = "text", text = text })
  end
  for _, tool_call in ipairs(message.tools and message.tools.calls or {}) do
    local called = tool_call["function"] or {}
    local ok, arguments = pcall(vim.json.decode, called.arguments)
    emit({ type = "tool_call", id = tool_call.id, name = called.name, arguments = ok and arguments or {} })
  end
end

---Replay a saved session, ending in `done` with its messages or in `error`
---@param opts { adapter: string, cwd: string, emit: fun(event: table), id: string }
---@return fun() stop
function M.resume(opts)
  local emit = opts.emit
  local function fail(message)
    emit({ type = "error", message = "AgentSDK: couldn't reopen the session: " .. message })
  end

  local task = vim.async.run(function()
    -- An id becomes part of a path, so it mustn't lead anywhere else
    if not opts.id:match("^%x+$") then
      return fail("it isn't a saved session's id")
    end
    local path = path_of(opts)
    local text, err = unwritten[path], nil
    if not text then
      text, err = async.read_file(path)
    end
    if not text then
      return fail(err or "it couldn't be read")
    end
    -- Nothing awaits this task, so an error the replay raised would leave the resume waiting forever
    local ok, messages = pcall(function()
      local saved = vim.json.decode(text:match("\n(.*)$"))
      for _, message in ipairs(saved) do
        replay({ emit = emit, message = message })
      end
      return saved
    end)
    if not ok then
      return fail("its file is damaged")
    end
    emit({ type = "done", messages = messages })
  end)
  return function()
    task:close()
  end
end

return M
