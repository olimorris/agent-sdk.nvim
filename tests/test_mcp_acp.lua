local fake_acp = dofile("tests/fake_acp.lua")
local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })

local eq = MiniTest.expect.equality

local agent

local OPTIONS = {
  { optionId = "yes", name = "Allow", kind = "allow_once" },
  { optionId = "no", name = "Reject", kind = "reject_once" },
}

-- How each agent reports a call to an MCP tool, then asks to run it
local AGENTS = {
  ["Claude Code"] = function(tool)
    local safe = tool:gsub("%.", "_")
    local tool_call = {
      toolCallId = tool,
      name = "mcp__my_db__" .. safe,
      title = "my_db: " .. safe,
      kind = "other",
      rawInput = { table = "users" },
    }
    return tool_call, tool_call
  end,
  Codex = function(tool)
    return {
      toolCallId = tool,
      title = "my_db: " .. tool,
      kind = "execute",
      rawInput = { server = "my_db", tool = tool, arguments = { table = "users" } },
      _meta = { is_mcp_tool_call = true },
    }, { toolCallId = tool, kind = "execute", status = "pending" }
  end,
}

local function finish(message)
  agent.send({ id = message.id, result = { stopReason = "end_turn" } })
end

local function make(opts)
  local adapter = { base = "acp", commands = { default = { "some-agent" } }, defaults = opts.defaults }
  agentsdk.setup({ adapters = { agent = adapter }, mcp_servers = opts.servers })
  return sdk.session({ adapter = sdk.adapter("agent"), mcp_servers = opts.names, on = opts.on })
end

local function database(config)
  return vim.tbl_extend("force", { command = { vim.v.progpath, "--serve" } }, config or {})
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agent = fake_acp.install()
      agent.on_prompt = finish
    end,
    post_case = function()
      agent.restore()
      agentsdk.setup({})
    end,
  },
})

T["the agent is given the named servers, with their credentials"] = function()
  local session = make({
    names = { "my.db" },
    servers = { ["my.db"] = database({ env = { TOKEN = "cmd:printf hunter2", UNSET = "UNSET" } }), other = database() },
  })
  session:prompt({ content = "hi" }):wait(2000)
  local params = agent.methods("session/new")[1].params
  eq(params.mcpServers, {
    {
      name = "my_db",
      command = vim.fn.exepath(vim.v.progpath),
      args = { "--serve" },
      env = { { name = "TOKEN", value = "hunter2" } },
    },
  })
  eq(params._meta.mcpStartupAwaitTimeoutMs, 10000)
end

T["the agent's own servers stay, unless the plugin's has the same name"] = function()
  local session = make({
    defaults = { mcpServers = { { name = "db", command = "old" }, { name = "mine", command = "mine" } } },
    names = { "db" },
    servers = { db = database() },
  })
  session:prompt({ content = "hi" }):wait(2000)
  local listed = vim.tbl_map(function(server)
    return { server.name, server.command }
  end, agent.methods("session/new")[1].params.mcpServers)
  eq(listed, { { "db", vim.fn.exepath(vim.v.progpath) }, { "mine", "mine" } })
end

T["a resumed session gets the servers too"] = function()
  agent.past = {}
  local session = make({ names = { "db" }, servers = { db = database() } })
  session:resume({ id = "old" }):wait(2000)
  eq(agent.methods("session/load")[1].params.mcpServers[1].name, "db")
end

T["a server whose command is missing is left out"] = function()
  local session = make({ names = { "db" }, servers = { db = { command = { "agentsdk-no-such-command" } } } })
  local _, err = session:prompt({ content = "hi" }):wait(2000)
  eq(err, nil)
  eq(agent.methods("session/new")[1].params.mcpServers, {})
end

T["a server can't take the name the SDK uses for the plugin's tools"] = function()
  local session = make({ names = { "agentsdk" }, servers = { agentsdk = database() } })
  local _, err = session:prompt({ content = "hi" }):wait(2000)
  eq(err.message, 'AgentSDK: an MCP server can\'t be named "agentsdk", as the SDK uses that name itself')
end

for name, report in pairs(AGENTS) do
  T[name .. " runs an allowed tool without asking, and the plugin decides the rest"] = function()
    local calls, asked = {}, {}
    agent.on_prompt = function(message)
      for id, tool in ipairs({ "read.rows", "delete_rows" }) do
        local tool_call, request = report(tool)
        agent.update(vim.tbl_extend("force", tool_call, { sessionUpdate = "tool_call" }))
        agent.send({
          id = 100 + id,
          method = "session/request_permission",
          params = { sessionId = "s1", toolCall = request, options = OPTIONS },
        })
      end
      vim.schedule(function()
        finish(message)
      end)
    end
    local session = make({
      names = { "my.db" },
      servers = { ["my.db"] = database({ allowed_tools = { "read.rows" } }) },
      on = {
        request = {
          permission = function(data)
            asked[#asked + 1] = { data.tool_call.name, data.tool_call.title, data.tool_call.arguments }
            data.respond("no")
          end,
          tool_call = function(data)
            calls[#calls + 1] = { data.name, data.arguments, data.needs_result }
          end,
        },
      },
    })
    session:prompt({ content = "hi" }):wait(2000)

    eq(calls, {
      { "mcp__my_db__read_rows", { table = "users" }, false },
      { "mcp__my_db__delete_rows", { table = "users" }, false },
    })
    eq(asked, { { "mcp__my_db__delete_rows", "my_db: delete_rows", { table = "users" } } })
    local answers = {}
    for _, message in ipairs(agent.sent) do
      if message.result and message.result.outcome then
        answers[message.id - 100] = message.result.outcome.optionId
      end
    end
    eq(answers, { "yes", "no" })
  end
end

return T
