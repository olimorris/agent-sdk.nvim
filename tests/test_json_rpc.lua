local Process = require("agentsdk.utils.json_rpc")

local eq = MiniTest.expect.equality

local logged, spawned

---Stand in for vim.system, keeping each process it starts in `spawned`
local function system(_, opts, on_exit)
  local handle = { calls = {}, sent = {} }
  function handle:write(data)
    if data == nil then
      table.insert(self.calls, "close stdin")
    else
      table.insert(self.sent, vim.json.decode(data))
    end
  end
  -- vim.system's close() sends SIGTERM first
  function handle:close()
    table.insert(self.calls, "sigterm")
  end
  function handle:is_closing()
    return self.has_exited == true
  end
  function handle.exit(code)
    handle.has_exited = true
    on_exit({ code = code, signal = 0 })
  end
  function handle.reply(message)
    opts.stdout(nil, vim.json.encode(message) .. "\n")
  end
  handle.stdout, handle.stderr = opts.stdout, opts.stderr
  table.insert(spawned, handle)
  return handle
end

local function make(args)
  local function record(kind)
    return function(value)
      table.insert(logged, { kind, value })
    end
  end
  return Process.new(vim.tbl_extend("force", {
    log = {
      received = record("received"),
      sent = record("sent"),
      stderr = record("stderr"),
      unreadable = record("unreadable"),
    },
    on_exit = function(exit)
      return ("exited with %d: %s"):format(exit.code, exit.last_stderr)
    end,
    on_message = function() end,
  }, args or {}))
end

---Make a process on a fake `vim.system` and start it
local function start(args)
  local process = make(args)
  eq({ process:start({ command = { "fake" }, env = {}, system = system }) }, { true })
  return process, spawned[#spawned]
end

---Send a request, and keep what it calls back with
local function send(process, method)
  local outcome = {}
  outcome.id = process:send({
    callback = function(result, failure)
      outcome.result, outcome.failure = result, failure
    end,
    method = method,
    params = {},
  })
  return outcome
end

---Let everything already scheduled run
local function settle()
  vim.wait(20)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      logged, spawned = {}, {}
    end,
  },
})

T["split_lines keeps an unfinished line and drops blank ones"] = function()
  eq(Process.split_lines("one"), { lines = {}, rest = "one" })
  eq(Process.split_lines("one\ntw"), { lines = { "one" }, rest = "tw" })
  eq(Process.split_lines("one\n\n \r\ntwo\n"), { lines = { "one", "two" }, rest = "" })
end

T["keep_last_line drops the lines before the last one with text"] = function()
  eq(Process.keep_last_line("one"), "one")
  eq(Process.keep_last_line("one\n"), "one\n")
  eq(Process.keep_last_line("one\n  two\n\n"), "  two\n\n")
  eq(Process.keep_last_line("one\ntwo\nth"), "th")
end

T["a message split across reads arrives whole"] = function()
  local messages = {}
  local _, handle = start({
    on_message = function(message)
      table.insert(messages, message.method)
    end,
  })
  handle.stdout(nil, '{"method":"fi')
  handle.stdout(nil, 'rst"}\n{"method":"second"}\n{"method"')
  settle()
  eq(messages, { "first", "second" })
  handle.stdout(nil, ':"third"}\n')
  settle()
  eq(messages, { "first", "second", "third" })
end

T["a line that isn't a message is logged, and the next one still arrives"] = function()
  local process, handle = start()
  local request = send(process, "one")
  handle.stdout(nil, "Listening...\n4\n")
  handle.reply({ id = request.id, result = "done" })
  settle()
  eq(request.result, "done")
  eq(vim.list_slice(logged, 2, 3), { { "unreadable", "Listening..." }, { "unreadable", "4" } })
end

T["null is kept unless the owner decodes it away"] = function()
  for _, case in ipairs({
    { decode = nil, expected = { title = vim.NIL } },
    { decode = { luanil = { object = true } }, expected = {} },
  }) do
    local process, handle = start({ decode = case.decode })
    local request = send(process, "one")
    handle.stdout(nil, ('{"id":%d,"result":{"title":null}}\n'):format(request.id))
    settle()
    eq(request.result, case.expected)
  end
end

T["replies reach their own requests, in any order"] = function()
  local process, handle = start()
  local one, two = send(process, "one"), send(process, "two")
  eq(handle.sent, {
    { id = one.id, jsonrpc = "2.0", method = "one", params = {} },
    { id = two.id, jsonrpc = "2.0", method = "two", params = {} },
  })
  handle.reply({ id = two.id, error = { code = 1, message = "no" } })
  handle.reply({ id = one.id, result = "yes" })
  -- A second reply to the same request has nothing to reach
  handle.reply({ id = one.id, result = "again" })
  settle()
  eq({ one.result, one.failure }, { "yes", nil })
  eq({ two.result, two.failure }, { nil, { reason = "error_reply", reply = { code = 1, message = "no" } } })
end

T["a request that times out is cancelled, and its late reply is ignored"] = function()
  local cancelled = {}
  local process, handle = start({
    on_cancel = function(id)
      table.insert(cancelled, id)
    end,
  })
  local result, failure = vim.async
    .run(function()
      return process:request({ method = "slow", params = {}, timeout = 20 })
    end)
    :wait(1000)
  eq({ result, failure }, { nil, { reason = "timeout" } })
  eq(cancelled, { handle.sent[1].id })
  eq(process._pending, {})
  handle.reply({ id = handle.sent[1].id, result = "late" })
  settle()
end

T["closing a request's task cancels it"] = function()
  for _, timeout in ipairs({ false, 1000 }) do
    local cancelled = {}
    local process, handle = start({
      on_cancel = function(id)
        table.insert(cancelled, id)
      end,
    })
    local task = vim.async.run(function()
      return process:request({ method = "slow", params = {}, timeout = timeout or nil })
    end)
    vim.wait(1000, function()
      return #handle.sent == 1
    end)
    task:close()
    settle()
    eq(cancelled, { handle.sent[1].id })
    eq(process._pending, {})
  end
end

T["a request fails when the process isn't running"] = function()
  local process = make()
  local request = send(process, "one")
  -- Never before `send` returns, as the caller doesn't have the id yet
  eq(request.failure, nil)
  settle()
  eq(request.failure, { reason = "not_running" })
  eq({ process:write({ method = "two" }), logged }, { false, {} })
end

T["every waiting request fails when the process exits, even if one raises"] = function()
  local process, handle = start()
  process:send({
    callback = function()
      error("a broken callback")
    end,
    method = "broken",
    params = {},
  })
  local one, two = send(process, "one"), send(process, "two")
  handle.stderr(nil, "starting\nout of ")
  handle.stderr(nil, "memory\n")
  handle.exit(3)
  settle()
  local failure = { message = "exited with 3: out of memory", reason = "stopped" }
  eq({ one.failure, two.failure }, { failure, failure })
  eq(process:is_running(), false)
end

T["every waiting request fails when the process is stopped, and on_exit isn't called"] = function()
  local exits = 0
  local process, handle = start({
    on_exit = function()
      exits = exits + 1
      return "exited"
    end,
  })
  local request = send(process, "one")
  process:stop("was stopped")
  eq(request.failure, { message = "was stopped", reason = "stopped" })
  handle.exit(0)
  settle()
  eq({ exits, process:is_running() }, { 0, false })
end

T["a stopped process's late output and exit don't reach its replacement"] = function()
  local messages = {}
  local process, old = start({
    on_message = function(message)
      table.insert(messages, message.method)
    end,
  })
  old.stdout(nil, '{"unfinished":')
  process:stop("was stopped")
  local _, new = process:start({ command = { "fake" }, env = {}, system = system }), spawned[2]
  local request = send(process, "one")

  old.reply({ method = "late" })
  old.stderr(nil, "old words\n")
  old.exit(1)
  settle()
  eq({ messages, request.failure, process:is_running() }, { {}, nil, true })

  new.reply({ id = request.id, result = "new" })
  settle()
  eq(request.result, "new")

  local last = send(process, "two")
  new.exit(2)
  settle()
  eq(last.failure.message, "exited with 2: ")
end

T["a command that can't be started returns an error"] = function()
  local process = make()
  local ok, err = process:start({ command = { "agentsdk-no-such-command" }, env = {} })
  eq({ ok, err:find("ENOENT", 1, true) ~= nil, process:is_running() }, { false, true, false })
end

T["stop"] = MiniTest.new_set()

T["stop"]["sends SIGTERM at once without an exit timeout"] = function()
  local process, handle = start()
  process:stop("was stopped")
  eq(handle.calls, { "sigterm" })
end

T["stop"]["closes stdin first with an exit timeout, then sends SIGTERM"] = function()
  local process, handle = start({ exit_timeout = 100 })
  process:stop("was stopped")
  settle()
  eq(handle.calls, { "close stdin" })
  vim.wait(1000, function()
    return #handle.calls == 2
  end)
  eq(handle.calls, { "close stdin", "sigterm" })
end

T["stop"]["never signals a process that exits once its stdin closes"] = function()
  local process, handle = start({ exit_timeout = 50 })
  process:stop("was stopped")
  handle.exit(0)
  vim.wait(150)
  eq(handle.calls, { "close stdin" })
end

---Start a real shell script, stop it, and time how long it takes to end
---@param script string
---@param exit_timeout? integer
---@return number milliseconds
local function time_stop(script, exit_timeout)
  local is_ready = false
  local process = make({
    exit_timeout = exit_timeout,
    on_message = function()
      is_ready = true
    end,
  })
  eq({ process:start({ command = { "sh", "-c", script }, env = {} }) }, { true })
  local pid = process._handle.pid
  MiniTest.finally(function()
    vim.uv.kill(pid, "sigkill")
  end)
  vim.wait(2000, function()
    return is_ready
  end)
  eq(is_ready, true)

  local began = vim.uv.hrtime()
  process:stop("was stopped")
  local has_ended = vim.wait(6000, function()
    return vim.uv.kill(pid, 0) ~= 0
  end, 10)
  eq(has_ended, true)
  return (vim.uv.hrtime() - began) / 1e6
end

local READY = [[echo '{"method":"ready"}'; ]]
local IGNORE_SIGTERM = "trap '' TERM; " .. READY .. "while :; do sleep 0.1; done"

T["stop"]["kills a real process 2 seconds after it ignores SIGTERM"] = function()
  local took = time_stop(IGNORE_SIGTERM)
  eq({ took >= 1900, took < 3500 }, { true, true })
end

T["stop"]["kills a real process that ignores its stdin closing and SIGTERM"] = function()
  local took = time_stop(IGNORE_SIGTERM, 200)
  eq({ took >= 2100, took < 3700 }, { true, true })
end

T["stop"]["lets a real process exit when its stdin closes"] = function()
  local took = time_stop(READY .. "cat >/dev/null", 2000)
  eq(took < 1500, true)
end

return T
