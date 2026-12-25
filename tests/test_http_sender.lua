-- A request's temporary files can hold credentials, so none may be left behind however the request ends
local Client = require("agentsdk.http").Client
local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local STREAM = fake_http.read("tests/stubs/anthropic_text.txt")

local fake, before
local fs_open, fs_write = vim.uv.fs_open, vim.uv.fs_write

---List the request files in Neovim's temp folder
---@return string[]
local function request_files()
  local folder = vim.fs.dirname(vim.fn.tempname())
  local files = vim.fn.glob(vim.fs.joinpath(folder, "*.json"), true, true)
  return vim.list_extend(files, vim.fn.glob(vim.fs.joinpath(folder, "*.headers"), true, true))
end

---Check that the test wrote request files, and that they're all deleted
---@param written string[]
local function expect_deleted(written)
  eq(#written > 0, true)
  vim.wait(1000, function()
    return #request_files() == #before
  end)
  -- Time for a write that's still going to put a file back
  vim.wait(30)
  eq(request_files(), before)
end

---@param on? table
---@return agentsdk.Session
local function make_session(on)
  agentsdk.setup({ adapters = { anthropic = { base = "anthropic", env = { api_key = "cmd:printf dummy-key" } } } })
  return sdk.session({ adapter = sdk.adapter("anthropic"), on = on })
end

---Replace one request file's write, and list the files there are when it starts
---@param holds string Text that only this file holds
---@param replacement fun(fd: integer, text: string, offset: integer, callback: function)
---@return string[] written
local function replace_write(holds, replacement)
  local written = {}
  vim.uv.fs_write = function(fd, text, offset, callback)
    if not text:find(holds, 1, true) then
      return fs_write(fd, text, offset, callback)
    end
    vim.list_extend(written, request_files())
    return replacement(fd, text, offset, callback)
  end
  return written
end

---GET a URL with a header that holds a key
---@return vim.async.Task
local function get()
  local client = Client.new({ adapter = { name = "test", env_replaced = {}, headers = { key = "dummy-key" } } })
  return vim.async.run(function()
    return client:get("https://example.com/models")
  end)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fake = fake_http.install()
      before = request_files()
    end,
    post_case = function()
      vim.uv.fs_open, vim.uv.fs_write = fs_open, fs_write
      fake.restore()
    end,
  },
})

T["POST"] = MiniTest.new_set()

T["POST"]["leaves no files when curl returns or fails"] = MiniTest.new_set({
  parametrize = {
    {
      function(call)
        fake_http.deliver(call, STREAM)
      end,
    },
    {
      function(call)
        fake_http.deliver(call, '{"error":{"message":"no"}}', 401)
      end,
      "no",
    },
    {
      function(call)
        fake_http.fail(call, "Could not resolve host")
      end,
      "Could not resolve host",
    },
  },
}, {
  function(answer, message)
    local written
    fake.on_call = function(call)
      written = request_files()
      answer(call)
    end
    local _, err = make_session():prompt({ content = "hi" }):wait(1000)

    eq(err and err.message, message)
    eq(#written, #before + 2)
    expect_deleted(written)
  end,
})

-- The body holds the prompt, and the headers hold the key
local EACH_FILE = { parametrize = { { "a prompt" }, { "dummy-key" } } }

T["POST"]["leaves no files when a write fails"] = MiniTest.new_set(EACH_FILE, {
  function(holds)
    local written = replace_write(holds, function(_, _, _, callback)
      callback("ENOSPC: no space left on device", nil)
    end)
    local _, err = make_session():prompt({ content = "a prompt" }):wait(1000)

    eq(err.message:find("ENOSPC", 1, true) ~= nil, true)
    eq(#fake.calls, 0)
    expect_deleted(written)
  end,
})

T["POST"]["leaves no files when a write is cut short"] = MiniTest.new_set(EACH_FILE, {
  function(holds)
    local written = replace_write(holds, function(fd, text, offset, callback)
      fs_write(fd, text:sub(1, 5), offset, callback)
    end)
    local _, err = make_session():prompt({ content = "a prompt" }):wait(1000)

    eq(err.message:find("only 5 of", 1, true) ~= nil, true)
    eq(#fake.calls, 0)
    expect_deleted(written)
  end,
})

T["POST"]["leaves no files when it's stopped during a write"] = MiniTest.new_set(EACH_FILE, {
  function(holds)
    local task
    local finish_write
    local written = replace_write(holds, function(fd, text, offset, callback)
      finish_write = function()
        fs_write(fd, text, offset, callback)
      end
      task:close()
    end)
    task = make_session():prompt({ content = "a prompt" })
    task:pwait(1000)
    -- The write ends well after the reply was stopped
    vim.wait(30)
    finish_write()

    expect_deleted(written)
    eq(#fake.calls, 0)
  end,
})

T["POST"]["leaves no files when it's stopped before a file is created"] = MiniTest.new_set({
  parametrize = { { ".json" }, { ".headers" } },
}, {
  function(suffix)
    local task, create_file
    vim.uv.fs_open = function(path, ...)
      if not vim.endswith(path, suffix) then
        return fs_open(path, ...)
      end
      local args = { path, ... }
      create_file = function()
        fs_open(unpack(args))
      end
      -- On the next tick, as a real stop can't land while the request is still being started
      vim.schedule(function()
        task:close()
      end)
    end
    task = make_session():prompt({ content = "hi" })
    task:pwait(1000)
    vim.wait(30)
    create_file()

    -- Long enough for the write to create the file, as there's nothing to wait for until it does
    vim.wait(100)
    eq(request_files(), before)
    eq(#fake.calls, 0)
  end,
})

T["POST"]["leaves no files when curl raises as it starts"] = function()
  local written
  Client.static.methods.post.default = function()
    written = request_files()
    error("no curl", 0)
  end
  local _, err = make_session():prompt({ content = "hi" }):wait(1000)

  eq(err.message, "AgentSDK: no curl")
  expect_deleted(written)
end

T["POST"]["leaves no files when it's stopped while curl runs"] = function()
  local written, task
  local events = {}
  local function record(event)
    table.insert(events, event)
  end
  fake.on_call = function(call)
    written = request_files()
    task:close()
    fake_http.deliver(call, STREAM)
  end
  task = make_session({ text = record, done = record }):prompt({ content = "hi" })
  task:pwait(1000)

  expect_deleted(written)
  eq(fake.calls[1].job.killed, true)
  eq(events, {})
end

T["POST"]["leaves no files when an adapter handler raises at the end"] = function()
  local written
  fake.on_call = function(call)
    written = request_files()
    fake_http.deliver(call, STREAM)
  end
  local session = make_session()
  session.adapter.handlers.lifecycle.on_exit = function()
    error("on_exit broke", 0)
  end
  session:prompt({ content = "hi" })
  -- Neovim reports the error, which would fill the test's output
  vim.cmd("silent! call v:lua.vim.wait(100)")
  session:close()

  eq(vim.v.errmsg:find("on_exit broke", 1, true) ~= nil, true)
  expect_deleted(written)
end

T["GET"] = MiniTest.new_set()

T["GET"]["leaves no headers file when it succeeds"] = function()
  local written
  fake.on_get = function(call)
    written = request_files()
    call.opts.callback({ status = 200, headers = {}, body = "[]", exit = 0 })
  end
  local response, err = get():wait(1000)

  eq({ response.status, response.body, err }, { 200, "[]", nil })
  eq(#written, #before + 1)
  expect_deleted(written)
end

T["GET"]["leaves no headers file when curl fails"] = function()
  local written
  fake.on_get = function(call)
    written = request_files()
    fake_http.fail(call, "Could not resolve host")
  end
  local response, err = get():wait(1000)

  eq({ response, err }, { nil, "Could not resolve host" })
  expect_deleted(written)
end

T["GET"]["leaves no headers file when it's stopped while curl runs"] = function()
  local written, task
  fake.on_get = function()
    written = request_files()
    task:close()
  end
  task = get()
  task:pwait(1000)

  expect_deleted(written)
  eq(fake.gets[1].job.killed, true)
end

T["events are emitted outside the request's task"] = function()
  local TOOL_CALL = 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"Hi","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"weather","arguments":"{}"}}]}}]}\n'
    .. 'data: {"choices":[],"usage":{"prompt_tokens":3,"completion_tokens":1,"total_tokens":4}}\ndata: [DONE]\n'
  agentsdk.setup({ adapters = { openai = { base = "openai", env = { api_key = "cmd:printf dummy-key" } } } })
  fake.on_call = function(call)
    fake_http.deliver(call, TOOL_CALL)
  end
  local outside = {}
  local connection = require("agentsdk.http").connect({ adapter = sdk.adapter("openai") })
  connection:request({
    request = { messages = { { role = "user", content = "hi" } } },
    emit = function(event)
      -- Only the main loop has no coroutine
      table.insert(outside, { event.type, coroutine.running() == nil })
    end,
  })
  vim.wait(1000, function()
    return #outside == 4
  end)
  connection:close()

  eq(outside, { { "text", true }, { "usage", true }, { "tool_call", true }, { "done", true } })
end

return T
