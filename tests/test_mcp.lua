local Client = require("agentsdk.mcp")

local eq = MiniTest.expect.equality

local clients, path

local function connect(config)
  config = vim.tbl_deep_extend("force", {
    command = { vim.v.progpath, "--clean", "-l", "tests/fake_mcp.lua" },
    env = { MCP_LOG = path },
  }, config or {})
  local client = Client.new({ name = "fake", config = config })
  clients[#clients + 1] = client
  return client
end

local function run(func)
  return vim.async.run(func):wait(5000)
end

local function call(client, name, arguments)
  return run(function()
    return client:call({ name = name, arguments = arguments })
  end)
end

local function lines()
  return vim.uv.fs_stat(path) and vim.fn.readfile(path) or {}
end

local function sent(method)
  return vim.tbl_filter(
    function(message)
      return message.method == method
    end,
    vim.tbl_map(function(line)
      return line == "EOF" and {} or vim.json.decode(line)
    end, lines())
  )
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      clients, path = {}, vim.fn.tempname()
    end,
    post_case = function()
      for _, client in ipairs(clients) do
        client:close()
      end
    end,
  },
})

for _, era in ipairs({ "modern", "legacy" }) do
  T[era .. " servers list every page of tools and run a call"] = function()
    local client = connect({ env = { MCP_ERA = era } })
    local tools, err = run(function()
      return client:tools()
    end)
    eq(err, nil)
    eq(tools, {
      { name = "echo", description = "Repeat text", parameters = { type = "object" } },
      { name = "env", description = "Read a variable", parameters = { type = "object" } },
    })
    eq(call(client, "echo", { text = "héllo\nthere" }), { content = "héllo\nthere\n[image]", is_error = false })
    eq(#sent("server/discover"), 1)
    eq(#sent("initialize"), era == "legacy" and 1 or 0)
  end
end

T["a server on versions the SDK doesn't know says which it supports"] = function()
  local result, err = call(connect({ env = { MCP_ERA = "future" } }), "echo", { text = "hi" })
  eq(result, nil)
  eq(err, "the MCP server fake only supports MCP 2030-01-01")
  eq(#sent("initialize"), 0)
end

T["an older server that ignores the first request still works"] = function()
  local client = connect({ env = { MCP_ERA = "silent" }, timeout = 500 })
  eq(call(client, "echo", { text = "hi" }).is_error, false)
  eq(#sent("initialize"), 1)
end

T["an older server's ping is answered"] = function()
  call(connect({ env = { MCP_ERA = "legacy" } }), "echo", { text = "hi" })
  local answers = vim.tbl_filter(function(line)
    return line:find('"id":"s1"', 1, true) ~= nil
  end, lines())
  eq(#answers, 1)
  eq(vim.json.decode(answers[1]).result, {})
end

T["a failed tool is told apart from a failed request"] = function()
  local client = connect()
  eq(call(client, "fail"), { content = "no such page", is_error = true })
  local result, err = call(client, "nope")
  eq(result, nil)
  eq(err, "the MCP server fake said: Unknown tool: nope")
end

T["a call with no arguments sends an object"] = function()
  call(connect(), "env", {})
  eq(table.concat(lines()):find('"arguments":{}', 1, true) ~= nil, true)
end

T["structured content is sent as JSON when there's no text"] = function()
  eq(call(connect(), "structured").content, '{"rows":2}')
end

T["env reads credentials as an adapter's does, and drops unset ones"] = function()
  eq(call(connect({ env = { MCP_SECRET = "cmd:printf hunter2" } }), "env").content, "hunter2")
  eq(call(connect({ env = { MCP_SECRET = "MCP_SECRET" } }), "env").content, "nil")
end

T["a missing command is an error, not a crash"] = function()
  local client = Client.new({ name = "gone", config = { command = { "agentsdk-no-such-command" } } })
  local result, err = call(client, "echo")
  eq(result, nil)
  eq(vim.startswith(err, "the MCP server gone couldn't start: "), true)
end

T["a crash fails the call without the server's stderr, and the next call restarts the server"] = function()
  local client = connect()
  local result, err = call(client, "crash")
  eq(result, nil)
  eq(err, "the MCP server fake exited with code 3")
  eq(call(client, "echo", { text = "back" }).is_error, false)
  eq(#sent("server/discover"), 2)
end

T["stopping one caller leaves the server running for another"] = function()
  local client = connect()
  local stopped = vim.async.run(function()
    return client:tools()
  end)
  local other = vim.async.run(function()
    return client:call({ name = "echo", arguments = { text = "still here" } })
  end)
  vim.schedule(function()
    stopped:close()
  end)
  eq(other:wait(5000).is_error, false)
  eq(#sent("server/discover"), 1)
end

T["stopping a call tells the server"] = function()
  local client = connect()
  local task = vim.async.run(function()
    return client:call({ name = "hang" })
  end)
  vim.wait(5000, function()
    return #sent("tools/call") == 1
  end)
  task:close()
  vim.wait(5000, function()
    return #sent("notifications/cancelled") == 1
  end)
  eq(sent("notifications/cancelled")[1].params.requestId, sent("tools/call")[1].id)
end

T["close fails a call in progress and lets the server exit by itself"] = function()
  local client = connect()
  local task = vim.async.run(function()
    return client:call({ name = "hang" })
  end)
  vim.wait(5000, function()
    return #sent("tools/call") == 1
  end)
  client:close()
  local _, err = task:wait(5000)
  eq(err, "the MCP server fake was stopped")
  vim.wait(1500, function()
    return lines()[#lines()] == "EOF"
  end)
  eq(lines()[#lines()], "EOF")
end

---Start a call, and wait until its slow credential is being read
local function call_while_reading()
  local reading = vim.fn.tempname()
  local client = connect({ env = { MCP_SECRET = ("cmd:touch %s; sleep 0.3; printf k"):format(reading) } })
  local task = vim.async.run(function()
    return client:call({ name = "env" })
  end)
  local started = vim.wait(5000, function()
    return vim.uv.fs_stat(reading) ~= nil
  end)
  eq(started, true)
  return client, task
end

T["close while a credential is being read keeps the server from starting"] = function()
  local client, task = call_while_reading()
  client:close()
  local result, err = task:wait(5000)
  eq(result, nil)
  eq(err, "the MCP server fake was stopped")
  -- Long enough for the credential to be read and a server to start
  vim.wait(1000, function()
    return client._process:is_running()
  end)
  eq(client._process:is_running(), false)
end

T["a call after close starts the server, even while the old credential is still being read"] = function()
  local client, stopped = call_while_reading()
  client:close()
  eq(call(client, "env"), { content = "k", is_error = false })
  local _, err = stopped:wait(5000)
  eq(err, "the MCP server fake was stopped")
  eq(#sent("server/discover"), 1)
end

T["close while an env function is blocking keeps the server from starting"] = function()
  local client
  client = connect({
    env = {
      MCP_SECRET = function()
        client:close()
        return "k"
      end,
    },
  })
  local result, err = call(client, "env")
  eq(result, nil)
  eq(err, "the MCP server fake was stopped")
  eq(client._process:is_running(), false)
end

T["a start that close stopped leaves the next one alone"] = function()
  local reads = 0
  local client = connect({
    env = {
      MCP_SECRET = function()
        reads = reads + 1
        if reads == 1 then
          vim.async.sleep(1000)
        end
        return "k"
      end,
    },
  })
  local stopped = vim.async.run(function()
    return client:call({ name = "env" })
  end)
  vim.wait(1000, function()
    return reads == 1
  end)
  client:close()
  eq(call(client, "env"), { content = "k", is_error = false })
  local _, err = stopped:wait(5000)
  eq(err, "the MCP server fake was stopped")
end

T["a server that dies just as it's ready is started again on the next call"] = function()
  local client = connect()
  client._negotiate = function()
    client._negotiate = nil
    local success, err = client:_negotiate()
    client._process._handle:kill("sigkill")
    while client._process:is_running() do
      vim.async.sleep(5)
    end
    return success, err
  end
  local result, err = call(client, "echo", { text = "hi" })
  eq(result, nil)
  eq(err, "the MCP server fake stopped before it was ready")
  eq(call(client, "echo", { text = "back" }).is_error, false)
end

T["close kills a server that ignores both its stdin closing and SIGTERM"] = function()
  local server = vim.fn.shellescape(vim.v.progpath) .. " --clean -l tests/fake_mcp.lua"
  local client = connect({
    command = { "sh", "-c", ("trap '' TERM; %s; while :; do sleep 0.1; done"):format(server) },
  })
  eq(call(client, "echo", { text = "hi" }).is_error, false)
  local pid = client._process._handle.pid
  MiniTest.finally(function()
    vim.uv.kill(pid, "sigkill")
  end)
  client:close()
  local exited = vim.wait(8000, function()
    return vim.uv.kill(pid, 0) ~= 0
  end)
  eq(exited, true)
end

return T
