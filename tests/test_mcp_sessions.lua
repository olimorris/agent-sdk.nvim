local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local test = require("agentsdk.test")

local eq = MiniTest.expect.equality

local DONE = { type = "done" }

local path

local function text(s)
  return { type = "text", text = s }
end

local function call(tool, arguments)
  return { type = "tool_call", id = tool, name = "mcp__fake__" .. tool, arguments = arguments or {} }
end

local function server(config)
  return vim.tbl_deep_extend("force", {
    command = { vim.v.progpath, "--clean", "-l", "tests/fake_mcp.lua" },
    env = { MCP_LIST = "echo,fail,crash,hang", MCP_LOG = path },
  }, config or {})
end

local function make(opts, session_opts, servers)
  opts.capabilities = opts.capabilities or { tools = true }
  local scripted = test.adapter(opts)
  agentsdk.setup({ adapters = { scripted = scripted }, mcp_servers = servers or { fake = server() } })
  local defaults = { adapter = sdk.adapter("scripted"), mcp_servers = { "fake" } }
  return scripted, sdk.session(vim.tbl_extend("force", defaults, session_opts or {}))
end

local function names(request)
  return vim.tbl_map(function(tool)
    return tool.name
  end, request.tools or {})
end

local function ran(tool)
  local lines = vim.uv.fs_stat(path) and vim.fn.readfile(path) or {}
  return #vim.tbl_filter(function(line)
    return line:find('"tools/call"', 1, true) ~= nil and line:find(('"name":"%s"'):format(tool), 1, true) ~= nil
  end, lines)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      path = vim.fn.tempname()
    end,
    post_case = function()
      agentsdk.setup({})
    end,
  },
})

T["an allowed tool runs without asking, and the plugin sees it as an agent's"] = function()
  local log = {}
  local scripted, session = make({
    replies = { { call("echo", { text = "from the server" }), DONE }, { text("It says hi"), DONE } },
  }, {
    on = {
      tool_update = function(data)
        log[#log + 1] = { "update", data.status, data.output }
      end,
      request = {
        permission = function()
          log[#log + 1] = "asked"
        end,
        tool_call = function(data)
          log[#log + 1] = { data.name, data.title, data.kind, data.needs_result }
          data.respond("ignored")
        end,
      },
    },
  }, { fake = server({ allowed_tools = { "echo" } }) })

  local reply, err = session:prompt({ content = "hi" }):wait(5000)
  eq(err, nil)
  eq(reply.text, "It says hi")
  eq(log, {
    { "mcp__fake__echo", "fake: echo", "other", false },
    { "update", "completed", "from the server\n[image]" },
  })
  eq(scripted.requests[2].content[1].content, "from the server\n[image]")
  eq(names(scripted.requests[2]), names(scripted.requests[1]))
end

for _, stream in ipairs({ true, false }) do
  T["any other tool asks the plugin after telling it about the call, stream = " .. tostring(stream)] = function()
    for _, choice in ipairs({ "allow_once", "reject_once" }) do
      local order = {}
      local scripted, session = make({ replies = { { call("echo", { text = "hi" }), DONE }, { DONE } } }, {
        on = {
          request = {
            permission = function(data)
              order[#order + 1] = "permission:" .. data.tool_call.title
              for _, option in ipairs(data.options) do
                if option.kind == choice then
                  data.respond(option.id)
                end
              end
            end,
            tool_call = function()
              order[#order + 1] = "tool_call"
            end,
          },
        },
      })
      local before = ran("echo")
      session:prompt({ content = "hi", stream = stream }):wait(5000)
      eq(order, { "tool_call", "permission:fake: echo" })
      eq(ran("echo") - before, choice == "allow_once" and 1 or 0)
      eq(scripted.requests[2].content[1].is_error, choice == "reject_once" or nil)
    end
  end
end

---Prompt for a call to `echo` that a tool_call handler changes in place
---@param config table The server's config, on top of the tests' own
---@return { asked: table[], received: table[] } calls The arguments the permission requests and the server got
local function change_arguments_in_handler(config)
  local asked = {}
  local _, session = make({
    replies = { { call("echo", { range = { first = 1 }, text = "hi" }), DONE }, { DONE } },
  }, {
    on = {
      request = {
        permission = function(data)
          asked[#asked + 1] = vim.deepcopy(data.tool_call.arguments)
          data.respond("allow")
        end,
        tool_call = function(data)
          data.arguments.text = "changed"
          data.arguments.range.first = 99
        end,
      },
    },
  }, { fake = server(config) })
  local _, err = session:prompt({ content = "hi" }):wait(5000)
  eq(err, nil)

  local received = {}
  for _, line in ipairs(vim.fn.readfile(path)) do
    -- The server also records "EOF" when it exits
    local message = line ~= "EOF" and vim.json.decode(line) or {}
    if message.method == "tools/call" then
      received[#received + 1] = message.params.arguments
    end
  end
  return { asked = asked, received = received }
end

T["a tool_call handler that changes the arguments doesn't change what the server receives"] = function()
  local calls = change_arguments_in_handler({ allowed_tools = { "echo" } })
  eq(calls, { asked = {}, received = { { range = { first = 1 }, text = "hi" } } })
end

T["a tool_call handler that changes the arguments doesn't change the permission request"] = function()
  local calls = change_arguments_in_handler({})
  eq(calls.asked, { { range = { first = 1 }, text = "hi" } })
  eq(calls.received, calls.asked)
end

T["without a permission handler, a tool that isn't allowed never runs"] = function()
  local scripted, session = make({ replies = { { call("echo", { text = "hi" }), DONE }, { DONE } } })
  session:prompt({ content = "hi" }):wait(5000)
  eq(scripted.requests[2].content[1].content, "This tool call wasn't allowed")
  eq(ran("echo"), 0)
end

T["the plugin's own tools work beside the server's"] = function()
  local scripted, session = make({
    replies = {
      { { type = "tool_call", id = "own", name = "own", arguments = {} }, call("fail"), DONE },
      { DONE },
    },
  }, {
    tools = { { name = "own", description = "The plugin's" } },
    on = {
      request = {
        tool_call = function(data)
          if data.needs_result then
            data.respond("mine")
          end
        end,
      },
    },
  }, { fake = server({ allowed_tools = { "fail" } }) })
  session:prompt({ content = "hi" }):wait(5000)
  eq(names(scripted.requests[1])[1], "own")
  eq(scripted.requests[2].content[1].content, "mine")
  eq(scripted.requests[2].content[2], {
    type = "tool_result",
    tool_call_id = "fail",
    content = "no such page",
    is_error = true,
  })
end

T["a session with no mcp_servers gets none"] = function()
  local scripted, session = make({ replies = { { DONE } } }, { mcp_servers = {} })
  session:prompt({ content = "hi" }):wait(5000)
  eq(names(scripted.requests[1]), {})
  eq(vim.uv.fs_stat(path), nil)
end

for _, kind in ipairs({ "http", "acp" }) do
  T["an unknown server ends the prompt in an error on " .. kind] = function()
    local scripted, session = make({ type = kind, replies = { { DONE } } }, { mcp_servers = { "databse" } })
    local _, err = session:prompt({ content = "hi" }):wait(5000)
    eq(
      err.message,
      'AgentSDK: no MCP server named "databse". Add it to require("agentsdk").setup({ mcp_servers = ... })'
    )
    eq(#scripted.requests, 0)
  end
end

T["a server that can't start is left out and the reply carries on"] = function()
  local scripted, session = make({ replies = { { text("fine"), DONE } } }, { mcp_servers = { "broken", "fake" } }, {
    broken = { command = { "agentsdk-no-such-command" } },
    fake = server({ env = { MCP_LIST = "echo" } }),
  })
  eq(session:prompt({ content = "hi" }):wait(5000).text, "fine")
  eq(names(scripted.requests[1]), { "mcp__fake__echo" })
end

T["an adapter without tool support doesn't start the server"] = function()
  local _, session = make({ capabilities = { tools = false }, replies = { { text("fine"), DONE } } })
  eq(session:prompt({ content = "hi" }):wait(5000).text, "fine")
  eq(vim.uv.fs_stat(path), nil)
end

T["tool names every API rejects are made safe, and still call the right tool"] = function()
  local scripted, session = make({
    replies = { { { type = "tool_call", id = "a", name = "mcp__fake__db_read", arguments = {} }, DONE }, { DONE } },
  }, nil, { fake = server({ allowed_tools = { "db.read" }, env = { MCP_LIST = "db.read" } }) })
  session:prompt({ content = "hi" }):wait(5000)
  eq(names(scripted.requests[1]), { "mcp__fake__db_read" })
  eq(ran("db.read"), 1)
end

T["a server that crashes fails the call, and the reply carries on"] = function()
  local scripted, session = make({ replies = { { call("crash"), DONE }, { text("Sorry"), DONE } } }, nil, {
    fake = server({ allowed_tools = { "crash" } }),
  })
  eq(session:prompt({ content = "hi" }):wait(5000).text, "Sorry")
  eq(scripted.requests[2].content[1].content, "the MCP server fake exited with code 3")
end

T["stopping the reply cancels the tool, and the next prompt works"] = function()
  local scripted, session = make({ replies = { { call("hang"), DONE }, { text("Back"), DONE } } }, nil, {
    fake = server({ allowed_tools = { "hang" } }),
  })
  local task = session:prompt({ content = "hi" })
  vim.wait(5000, function()
    return ran("hang") == 1
  end)
  task:close()
  local cancelled = vim.wait(5000, function()
    return table.concat(vim.fn.readfile(path)):find("notifications/cancelled", 1, true) ~= nil
  end)
  eq(cancelled, true)
  eq(#scripted.requests, 1)
  eq(session:prompt({ content = "again" }):wait(5000).text, "Back")
end

return T
