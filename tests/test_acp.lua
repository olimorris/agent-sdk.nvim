local Connection = require("agentsdk.acp")
local agentsdk = require("agentsdk")
local config_options = require("agentsdk.acp.config_options")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_acp = dofile("tests/fake_acp.lua")

local eq = MiniTest.expect.equality

local agent

local function chunk(text)
  return { sessionUpdate = "agent_message_chunk", content = { type = "text", text = text } }
end

local function finish(message, result)
  agent.send({ id = message.id, result = result or { stopReason = "end_turn" } })
end

local function acp(overrides)
  return vim.tbl_deep_extend("force", { base = "acp", commands = { default = { "some-agent" } } }, overrides or {})
end

local function make(session_opts, adapter)
  agentsdk.setup({ adapters = { agent = adapter or acp() } })
  session_opts = session_opts or {}
  session_opts.adapter = sdk.adapter("agent")
  return sdk.session(session_opts)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agent = fake_acp.install()
    end,
    post_case = function()
      agent.restore()
    end,
  },
})

T["the agent is started on the first prompt, not before"] = function()
  local session = make()
  vim.wait(20)
  eq(#agent.spawns, 0)

  agent.on_prompt = finish
  session:prompt({ content = "hi" }):wait(1000)
  eq(#agent.spawns, 1)
  eq(agent.spawns[1].cmd, { "some-agent" })
end

T["an adapter with no command says how to set one"] = function()
  local _, err = make(nil, "acp"):prompt({ content = "hi" }):wait(1000)
  eq(err.message:find("has no command to start its agent. Set commands.default", 1, true) ~= nil, true)
  eq(#agent.spawns, 0)
end

T["an unset env variable isn't passed to the agent as its own name"] = function()
  agent.on_prompt = finish
  make(nil, acp({ env = { AGENTSDK_UNSET = "AGENTSDK_UNSET", AGENTSDK_SET = "cmd:printf token" } }))
    :prompt({ content = "hi" })
    :wait(1000)
  eq(agent.spawns[1].opts.env, { AGENTSDK_SET = "token" })
end

T["an env value set to an empty string reaches the agent as an empty string"] = function()
  agent.on_prompt = finish
  make(nil, acp({ env = { AGENTSDK_EMPTY = "" } })):prompt({ content = "hi" }):wait(1000)
  eq(agent.spawns[1].opts.env, { AGENTSDK_EMPTY = "" })
end

T["an env value that resolves to an empty string isn't passed to the agent"] = function()
  agent.on_prompt = finish
  local env = {
    AGENTSDK_EMPTY = function()
      return ""
    end,
  }
  make(nil, acp({ env = env })):prompt({ content = "hi" }):wait(1000)
  eq(agent.spawns[1].opts.env, {})
end

T["auth"] = MiniTest.new_set()

T["auth"]["without an auth method the agent signs in with what it has"] = function()
  agent.auth_methods = { { id = "claude-login", name = "Log in" } }
  agent.on_prompt = finish
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  eq(err, nil)
  eq(#agent.methods("authenticate"), 0)
end

T["auth"]["the user's auth method is used to sign in"] = function()
  agent.auth_methods = { { id = "api-key", name = "API key" }, { id = "chat-gpt", name = "ChatGPT" } }
  agent.on_prompt = finish
  make(nil, acp({ defaults = { auth_method = "chat-gpt" } })):prompt({ content = "hi" }):wait(1000)
  eq(agent.methods("authenticate")[1].params, { methodId = "chat-gpt" })
end

T["auth"]["an auth method the agent doesn't offer is an error that lists the ones it does"] = function()
  agent.auth_methods = { { id = "api-key", name = "API key" } }
  local _, err = make(nil, acp({ defaults = { auth_method = "oauth" } })):prompt({ content = "hi" }):wait(1000)
  eq(err.message, "AgentSDK: the agent doesn't offer the auth method oauth, only api-key")
end

T["auth"]["a session the agent refuses names its auth methods"] = function()
  agent.auth_methods = { { id = "claude-login", name = "Log in" } }
  agent.session_new_error = "Authentication required"
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  eq(
    err.message,
    "AgentSDK: the agent couldn't start a session: Authentication required. If the agent needs signing in, give it a credential in env or set defaults.auth_method to one of: claude-login"
  )
end

T["the editor offers no file access or terminals"] = function()
  agent.on_prompt = finish
  make():prompt({ content = "hi" }):wait(1000)

  local capabilities = agent.methods("initialize")[1].params.clientCapabilities
  eq(capabilities.fs, { readTextFile = false, writeTextFile = false })
  eq(capabilities.terminal, false)
end

T["streams text and reasoning, then done with usage"] = function()
  agent.on_prompt = function(message)
    agent.update({ sessionUpdate = "agent_thought_chunk", content = { type = "text", text = "hmm" } })
    agent.update(chunk("Hel"))
    agent.update(chunk("lo"))
    finish(message, { stopReason = "end_turn", usage = { inputTokens = 10, outputTokens = 4 } })
  end

  local texts = {}
  local reply = make({ on = {
      text = function(event)
        texts[#texts + 1] = event.text
      end,
    } })
    :prompt({ content = "hi" })
    :wait(1000)

  eq(texts, { "Hel", "lo" })
  eq(reply.text, "Hello")
  eq(reply.reasoning, "hmm")
  eq(reply.usage, { input_tokens = 10, output_tokens = 4 })
end

T["the reasoning capability is on, as an agent's thoughts reach the handler"] = function()
  agent.on_prompt = function(message)
    agent.update({ sessionUpdate = "agent_thought_chunk", content = { type = "text", text = "hmm" } })
    finish(message)
  end

  local heard = {}
  local session = make({ on = {
    reasoning = function(event)
      heard[#heard + 1] = event.text
    end,
  } })
  session:prompt({ content = "hi" }):wait(1000)

  eq(heard, { "hmm" })
  eq(session.adapter.capabilities.reasoning, true)
end

T["usage uses the same field names as HTTP adapters"] = function()
  agent.on_prompt = function(message)
    finish(message, {
      stopReason = "end_turn",
      usage = { inputTokens = 930, outputTokens = 4, cachedReadTokens = 900, cachedWriteTokens = 20, totalTokens = 934 },
    })
  end
  local reply = make():prompt({ content = "hi" }):wait(1000)
  eq(reply.usage, {
    input_tokens = 930,
    output_tokens = 4,
    cache_read_input_tokens = 900,
    cache_creation_input_tokens = 20,
  })
end

T["cached tokens an agent leaves out of its input count are added back"] = function()
  -- Claude Code and Codex leave them out of inputTokens, but not out of totalTokens
  local usage = { inputTokens = 1000, outputTokens = 4, cachedReadTokens = 900, cachedWriteTokens = 20 }
  local with_total = Connection.to_usage(vim.tbl_extend("error", usage, { totalTokens = 1924 }))
  eq({ with_total.input_tokens, with_total.output_tokens }, { 1920, 4 })

  -- With no total, more cached tokens than input can only mean they were left out
  usage.inputTokens = 10
  local without_total = Connection.to_usage(usage)
  eq({ without_total.input_tokens, without_total.output_tokens }, { 930, 4 })
end

T["null cached counts in usage are left out"] = function()
  local usage = Connection.to_usage({
    inputTokens = 10,
    outputTokens = 4,
    cachedReadTokens = vim.NIL,
    cachedWriteTokens = vim.NIL,
    totalTokens = 14,
  })
  eq(usage, { type = "usage", input_tokens = 10, output_tokens = 4 })
end

T["the prompt is sent as content blocks to the agent's session"] = function()
  agent.on_prompt = finish
  make():prompt({ content = "hi" }):wait(1000)

  local prompt = agent.methods("session/prompt")[1].params
  eq(prompt.sessionId, "s1")
  eq(prompt.prompt, { { type = "text", text = "hi" } })
end

T["one agent process serves every prompt in the session"] = function()
  agent.on_prompt = finish
  local session = make()
  session:prompt({ content = "one" }):wait(1000)
  session:prompt({ content = "two" }):wait(1000)

  eq(#agent.spawns, 1)
  eq(#agent.methods("session/new"), 1)
  eq(#agent.methods("session/prompt"), 2)
end

T["the system prompt is appended to the agent's own"] = function()
  agent.on_prompt = finish
  make({ system_prompt = "Be brief." }):prompt({ content = "hi" }):wait(1000)

  eq(agent.methods("session/new")[1].params.systemPrompt, {
    mode = "append",
    content = { { type = "text", text = "Be brief." } },
  })
end

T["the system prompt isn't sent to an agent that can't take one"] = function()
  agent.system_prompt = false
  agent.on_prompt = finish
  make({ system_prompt = "Be brief." }):prompt({ content = "one" }):wait(1000)

  eq(agent.methods("session/new")[1].params.systemPrompt, nil)
  eq(agent.methods("session/prompt")[1].params.prompt, { { type = "text", text = "one" } })
end

T["the session's model is chosen through the agent's model option"] = function()
  agent.on_prompt = finish
  make({ model = "sonnet" }):prompt({ content = "hi" }):wait(1000)

  local set = agent.methods("session/set_config_option")[1].params
  eq(set, { sessionId = "s1", configId = "model", value = "sonnet" })
end

T["the agent's models are known once a session has started"] = function()
  agent.on_prompt = finish
  local session = make()
  eq(session.adapter.capabilities.models, {})
  eq(session.adapter:has_model("anything"), true)

  session:prompt({ content = "hi" }):wait(1000)
  eq(session.adapter.capabilities.models, { "opus", "sonnet" })
  eq(session.adapter:has_model("haiku"), false)
end

T["a model the agent doesn't have ends the prompt in an error"] = function()
  agent.on_prompt = finish
  local _, err = make({ model = "gpt" }):prompt({ content = "hi" }):wait(1000)

  eq(err.message, "AgentSDK: gpt isn't one of the agent's model options: opus, sonnet")
  eq(#agent.methods("session/prompt"), 0)
end

T["a model inside a group of the agent's options can be chosen"] = function()
  local model = {
    id = "model",
    category = "model",
    type = "select",
    currentValue = "opus",
    options = {
      { group = "anthropic", name = "Anthropic", options = { { value = "opus", name = "Opus" } } },
      { group = "openai", name = "OpenAI", options = { { value = "gpt", name = "GPT" } } },
    },
  }
  local change, err = config_options.change({ category = "model", config_options = { model }, value = "gpt" })

  eq(err, nil)
  eq(change, { id = "model", value = "gpt" })
end

T["the model is set before the other options, which can depend on it"] = function()
  agent.on_prompt = finish
  make({ mode = "Manual", model = "sonnet" }):prompt({ content = "hi" }):wait(1000)

  local sets = vim.tbl_map(function(message)
    return message.params.configId
  end, agent.methods("session/set_config_option"))
  eq(sets, { "model", "mode" })
end

T["the user's parameters set the agent's session options"] = function()
  agent.on_prompt = finish
  make(nil, acp({ parameters = { mode = "Manual" } })):prompt({ content = "hi" }):wait(1000)

  eq(agent.methods("session/set_config_option")[1].params, { sessionId = "s1", configId = "mode", value = "default" })
end

T["the session's mode wins over the user's parameters"] = function()
  agent.on_prompt = finish
  make({ mode = "Manual" }, acp({ parameters = { mode = "plan" } })):prompt({ content = "hi" }):wait(1000)

  eq(agent.methods("session/set_config_option")[1].params.value, "default")
end

T["parameters win over defaults.session_config_options"] = function()
  agent.on_prompt = finish
  make(nil, acp({ parameters = { mode = "Manual" }, defaults = { session_config_options = { mode = "plan" } } }))
    :prompt({ content = "hi" })
    :wait(1000)

  eq(agent.methods("session/set_config_option")[1].params.value, "default")
end

T["tool calls carry the spec's fields and needs_result false"] = function()
  agent.on_prompt = function(message)
    agent.update({
      sessionUpdate = "tool_call",
      toolCallId = "t1",
      title = "Read lua/init.lua",
      name = "Read",
      kind = "read",
      rawInput = { path = "lua/init.lua" },
      _meta = { claudeCode = { toolName = "Read" } },
    })
    finish(message)
  end

  local seen
  local reply = make({ on = {
      request = {
        tool_call = function(call)
          seen = call
        end,
      },
    } })
    :prompt({ content = "hi" })
    :wait(1000)

  eq({ seen.id, seen.title, seen.kind, seen.needs_result }, { "t1", "Read lua/init.lua", "read", false })
  eq(seen.name, "Read")
  eq(seen.arguments, { path = "lua/init.lua" })
  eq(seen.meta, { claudeCode = { toolName = "Read" } })
  eq(seen.parent_id, nil)
  eq(#reply.tool_calls, 1)
end

T["a tool call keeps its name when an update sends null, and has none when the agent never names it"] = function()
  agent.on_prompt = function(message)
    agent.update({ sessionUpdate = "tool_call", toolCallId = "t1", title = "Read a.lua", name = "Read" })
    agent.update({ sessionUpdate = "tool_call_update", toolCallId = "t1", status = "completed", name = vim.NIL })
    agent.update({ sessionUpdate = "tool_call", toolCallId = "t2", title = "Read b.lua", name = vim.NIL })
    finish(message)
  end
  local reply = make():prompt({ content = "hi" }):wait(1000)

  eq({ reply.tool_calls[1].name, reply.tool_calls[2].name }, { "Read", nil })
end

T["a subagent's tool calls name the call that started it, and keep it through later updates"] = function()
  local from_subagent = { claudeCode = { toolName = "Read", parentToolUseId = "toolu_1" } }
  agent.on_prompt = function(message)
    agent.update({ sessionUpdate = "tool_call", toolCallId = "toolu_1", title = "Task", kind = "think" })
    agent.update({ sessionUpdate = "tool_call", toolCallId = "toolu_2", title = "Read a.lua", _meta = from_subagent })
    agent.update({
      sessionUpdate = "tool_call_update",
      toolCallId = "toolu_2",
      status = "in_progress",
      _meta = from_subagent,
    })
    agent.update({ sessionUpdate = "tool_call_update", toolCallId = "toolu_2", status = "completed" })
    finish(message)
  end

  local calls, updates = {}, {}
  local reply = make({
      on = {
        request = {
          tool_call = function(call)
            calls[call.id] = call
          end,
        },
        tool_update = function(update)
          updates[#updates + 1] = update
        end,
      },
    })
    :prompt({ content = "hi" })
    :wait(1000)

  eq({ calls.toolu_1.parent_id, calls.toolu_2.parent_id }, { nil, "toolu_1" })
  eq({ updates[1].parent_id, updates[2].parent_id }, { "toolu_1", nil })
  eq({ reply.tool_calls[1].parent_id, reply.tool_calls[2].parent_id }, { nil, "toolu_1" })
  eq(reply.tool_calls[2].status, "completed")
end

T["a permission request reaches the plugin and its choice goes back to the agent"] = function()
  agent.on_prompt = function(message)
    agent.send({
      id = 99,
      method = "session/request_permission",
      params = {
        sessionId = "s1",
        toolCall = { toolCallId = "t1", title = "rm -rf build", kind = "execute" },
        options = {
          { optionId = "yes", name = "Allow", kind = "allow_once" },
          { optionId = "no", name = "Reject", kind = "reject_once" },
        },
      },
    })
    agent.on_permission = function()
      finish(message)
    end
  end

  local seen
  make({
      on = {
        request = {
          permission = function(request)
            seen = request
            request.respond("yes")
            agent.on_permission()
          end,
        },
      },
    })
    :prompt({ content = "hi" })
    :wait(1000)

  eq(seen.tool_call.kind, "execute")
  eq(seen.options[1], { id = "yes", name = "Allow", kind = "allow_once" })
  local answer = vim.tbl_filter(function(message)
    return message.id == 99
  end, agent.sent)[1]
  eq(answer.result, { outcome = { outcome = "selected", optionId = "yes" } })
end

T["stopping a reply cancels the agent's turn and its open permission requests"] = function()
  agent.on_prompt = function()
    agent.send({
      id = 99,
      method = "session/request_permission",
      params = {
        sessionId = "s1",
        toolCall = { toolCallId = "t1", kind = "edit" },
        options = { { optionId = "yes", kind = "allow_once" } },
      },
    })
  end

  local task, stopped
  task = make({
    on = {
      error = function(event)
        stopped = event
      end,
      request = {
        permission = function()
          task:close()
        end,
      },
    },
  }):prompt({ content = "hi" })
  task:pwait(1000)
  vim.wait(50)

  eq(stopped.cancelled, true)
  eq(agent.methods("session/cancel")[1].params, { sessionId = "s1" })
  local answer = vim.tbl_filter(function(message)
    return message.id == 99
  end, agent.sent)[1]
  eq(answer.result, { outcome = { outcome = "cancelled" } })
end

T["a permission request left open when the prompt ends is cancelled, and a late answer is ignored"] = MiniTest.new_set({
  parametrize = {
    { { result = { stopReason = "end_turn" } }, "done" },
    { { error = { code = -32603, message = "overloaded" } }, "error" },
  },
})

T["a permission request left open when the prompt ends is cancelled, and a late answer is ignored"]["on"] = function(
  ending,
  expected
)
  local prompt_id
  agent.on_prompt = function(message)
    prompt_id = message.id
    agent.send({
      id = 99,
      method = "session/request_permission",
      params = {
        sessionId = "s1",
        toolCall = { toolCallId = "t1", kind = "edit" },
        options = { { optionId = "yes", kind = "allow_once" } },
      },
    })
  end

  local ended, pending
  make({
      on = {
        done = function()
          ended = "done"
        end,
        error = function()
          ended = "error"
        end,
        request = {
          permission = function(request)
            pending = request
            agent.send(vim.tbl_extend("force", { id = prompt_id }, ending))
          end,
        },
      },
    })
    :prompt({ content = "hi" })
    :pwait(1000)
  vim.wait(50)

  local function answers()
    return vim.tbl_map(
      function(message)
        return message.result
      end,
      vim.tbl_filter(function(message)
        return message.id == 99
      end, agent.sent)
    )
  end
  eq(ended, expected)
  eq(answers(), { { outcome = { outcome = "cancelled" } } })

  local sent = #agent.sent
  pending.respond("yes")
  vim.wait(20)
  eq(#agent.sent, sent)
end

T["a refusal ends the prompt in an error"] = function()
  agent.on_prompt = function(message)
    finish(message, { stopReason = "refusal" })
  end
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  eq(err.message, "The agent declined this request")
end

T["an error from the agent ends the prompt in an error"] = function()
  agent.on_prompt = function(message)
    agent.send({ id = message.id, error = { code = -32603, message = "Overloaded" } })
  end
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  eq(err.message, "Overloaded")
end

T["the agent exiting ends the prompt with its last words"] = function()
  agent.on_prompt = function()
    agent.exit(1, "starting\nnot logged in\n")
  end
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  eq(err.message, "the agent exited with code 1: not logged in")
end

T["once the agent has exited, every later prompt in the session ends in an error"] = function()
  agent.on_prompt = function()
    agent.exit(1, "crashed\n")
  end
  local session = make()
  session:prompt({ content = "one" }):wait(1000)

  agent.on_prompt = finish
  local _, err = session:prompt({ content = "two" }):wait(1000)
  eq(err.message, "AgentSDK: the agent exited with code 1: crashed")
  eq(#agent.spawns, 1)
end

T["an agent that exits before its session starts is started again on the next prompt"] = function()
  agent.silent.initialize = true
  local session = make()
  local task = session:prompt({ content = "one" })
  vim.wait(50, function()
    return #agent.methods("initialize") == 1
  end)
  agent.exit(1)
  task:pwait(1000)

  agent.silent.initialize = nil
  agent.on_prompt = finish
  local _, err = session:prompt({ content = "two" }):wait(1000)
  eq(#agent.spawns, 2)
  eq(err, nil)
end

T["a stopped turn's late updates don't reach the next prompt, which waits for the turn to end"] = function()
  local first
  agent.on_prompt = function(message)
    first = message
    agent.update(chunk("old"))
  end

  local session
  local task
  session = make({
    on = {
      text = function()
        task:close()
      end,
    },
  })
  task = session:prompt({ content = "one" })
  task:pwait(1000)

  session.on.text = nil
  agent.on_prompt = function(message)
    agent.update(chunk("new"))
    finish(message)
  end
  local second = session:prompt({ content = "two" })
  vim.wait(50)
  eq(#agent.methods("session/prompt"), 1)

  agent.update(chunk("late"))
  finish(first, { stopReason = "cancelled" })
  local reply = second:wait(1000)
  eq(reply.text, "new")
end

T["a prompt the agent answers without a stop reason ends in an error"] = function()
  agent.on_prompt = function(message)
    agent.send({ id = message.id, result = vim.NIL })
  end
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  eq(err.message, "the agent ended its turn without a stop reason")
end

T["an agent that never answers session/new ends the prompt in an error"] = function()
  agent.silent["session/new"] = true
  local _, err = make(nil, acp({ defaults = { timeout = 50 } })):prompt({ content = "hi" }):wait(1000)
  eq(err.message, "AgentSDK: the agent couldn't start a session: session/new timed out")
end

T["an agent that can't be started ends the prompt in an error"] = function()
  local _, err = make(nil, acp({ commands = { default = { "missing-agent" } } })):prompt({ content = "hi" }):wait(1000)
  eq(err.message, "AgentSDK: couldn't start missing-agent: ENOENT: no such file or directory")
end

T["closing the session stops the agent"] = function()
  agent.on_prompt = finish
  local session = make()
  session:prompt({ content = "hi" }):wait(1000)
  session:close()
  eq(agent.job.killed, "sigterm")
end

---Close a session whose agent is a shell script, and check that the script ends
---@param script string
---@param timeout number
---@return boolean
local function ends_after_close(script, timeout)
  Connection.system = vim.system
  local pid_path = vim.fn.tempname()
  local command = { "sh", "-c", script, "sh", pid_path }
  local session = make(nil, acp({ commands = { default = command } }))
  session:connect()

  local pid
  vim.wait(2000, function()
    pid = vim.uv.fs_stat(pid_path) and tonumber(vim.fn.readfile(pid_path)[1])
    return pid ~= nil
  end)
  assert(pid, "the agent didn't start")

  session:close()
  local has_ended = vim.wait(timeout, function()
    return vim.uv.kill(pid, 0) ~= 0
  end)
  if not has_ended then
    vim.uv.kill(pid, "sigkill")
  end
  return has_ended
end

T["closing the session kills an agent that ignores SIGTERM"] = function()
  eq(ends_after_close([[trap '' TERM; echo $$ > "$1"; while :; do sleep 0.1; done]], 5000), true)
end

T["closing the session stops an agent that exits on SIGTERM straight away"] = function()
  eq(ends_after_close([[echo $$ > "$1"; exec sleep 30]], 1000), true)
end

T["credentials in the adapter's MCP servers"] = MiniTest.new_set()

T["credentials in the adapter's MCP servers"]["are filled in, in args and env"] = function()
  agent.on_prompt = finish
  local servers = {
    {
      name = "github",
      command = "github-mcp-server",
      args = { "--token=${token}" },
      env = { { name = "GITHUB_TOKEN", value = "${token}" } },
    },
  }
  local session = make(nil, acp({ defaults = { mcpServers = servers }, env = { token = "cmd:printf secret" } }))
  local _, err = session:prompt({ content = "hi" }):wait(1000)

  eq(err, nil)
  eq(agent.methods("session/new")[1].params.mcpServers, {
    {
      name = "github",
      command = "github-mcp-server",
      args = { "--token=secret" },
      env = { { name = "GITHUB_TOKEN", value = "secret" } },
    },
  })
end

T["credentials in the adapter's MCP servers"]["are filled in at any depth but not in its name, and all else is sent as written"] = function()
  -- One table in two places, so a value that looks like a `${name}` would be filled in twice
  local shared = { value = "${tricky}" }
  local servers = {
    {
      name = "${token}-server",
      ["${token}"] = "key",
      _meta = {
        deep = { { name = "${token}", deeper = { "${token}", "${unknown}", 1, true, vim.NIL } } },
        list = {},
        object = vim.empty_dict(),
      },
      one = shared,
      two = shared,
    },
    function()
      return { name = "from-function", args = { "${token}" } }
    end,
  }
  local filled = Connection.fill_mcp_servers({
    defaults = { mcpServers = servers },
    env_replaced = { token = "secret", tricky = "${token}" },
  })
  eq(filled, {
    {
      name = "${token}-server",
      ["${token}"] = "key",
      _meta = {
        deep = { { name = "secret", deeper = { "secret", "${unknown}", 1, true, vim.NIL } } },
        list = {},
        object = {},
      },
      one = { value = "${token}" },
      two = { value = "${token}" },
    },
    { name = "from-function", args = { "secret" } },
  })
  -- `eq` can't tell an empty list from an empty object
  eq(vim.json.encode(filled[1]._meta.list), "[]")
  eq(vim.json.encode(filled[1]._meta.object), "{}")
end

T["the adapter's env reaches the agent's process"] = function()
  vim.env.AGENTSDK_TEST_TOKEN = "secret"
  agent.on_prompt = finish
  make(nil, acp({ env = { TOKEN = "AGENTSDK_TEST_TOKEN" } })):prompt({ content = "hi" }):wait(1000)
  vim.env.AGENTSDK_TEST_TOKEN = nil

  eq(agent.spawns[1].opts.env.TOKEN, "secret")
end

T["tool updates reach the plugin and fill in the reply's tool call"] = function()
  agent.on_prompt = function(message)
    agent.update({
      sessionUpdate = "tool_call",
      toolCallId = "t1",
      title = "Run tests",
      kind = "execute",
      status = "pending",
    })
    agent.update({
      sessionUpdate = "tool_call_update",
      toolCallId = "t1",
      status = "completed",
      rawOutput = { exit = 0 },
      _meta = { claudeCode = { toolName = "Bash" } },
    })
    finish(message)
  end

  local updates = {}
  local reply = make({ on = {
      tool_update = function(update)
        updates[#updates + 1] = update
      end,
    } })
    :prompt({ content = "hi" })
    :wait(1000)

  eq(#updates, 1)
  eq({ updates[1].id, updates[1].status }, { "t1", "completed" })
  eq(updates[1].output, { exit = 0 })
  eq(updates[1].meta, { claudeCode = { toolName = "Bash" } })
  eq({ reply.tool_calls[1].title, reply.tool_calls[1].status }, { "Run tests", "completed" })
end

local function answer_to(id)
  return vim.tbl_filter(function(message)
    return message.id == id and message.method == nil
  end, agent.sent)[1]
end

local function file_request(id, method, params)
  agent.send({ id = id, method = method, params = vim.tbl_extend("force", { sessionId = "s1" }, params) })
end

T["file requests"] = MiniTest.new_set()

T["file requests"]["each handler turns on only its own capability"] = function()
  agent.on_prompt = finish
  make({ on = { request = { read_file = function() end } } }):prompt({ content = "hi" }):wait(1000)
  make({ on = { request = { write_file = function() end } } }):prompt({ content = "hi" }):wait(1000)

  local inits = agent.methods("initialize")
  eq(inits[1].params.clientCapabilities.fs, { readTextFile = true, writeTextFile = false })
  eq(inits[2].params.clientCapabilities.fs, { readTextFile = false, writeTextFile = true })
  eq(inits[1].params.clientCapabilities.terminal, false)
end

T["file requests"]["a read reaches the plugin and its text goes back to the agent"] = function()
  agent.on_prompt = function(message)
    file_request(7, "fs/read_text_file", { path = "/p/a.lua", line = 3, limit = 10 })
    file_request(8, "fs/read_text_file", { path = "/p/b.lua" })
    agent.on_answered = function()
      finish(message)
    end
  end

  local seen = {}
  make({
      on = {
        request = {
          read_file = function(data)
            seen[#seen + 1] = data
            if data.path == "/p/a.lua" then
              data.respond("unsaved text")
              data.respond("ignored")
            else
              data.fail("no such buffer")
              agent.on_answered()
            end
          end,
        },
      },
    })
    :prompt({ content = "hi" })
    :wait(1000)

  eq({ seen[1].path, seen[1].line, seen[1].limit }, { "/p/a.lua", 3, 10 })
  eq({ seen[2].line, seen[2].limit }, { nil, nil })
  eq(answer_to(7).result, { content = "unsaved text" })
  eq(answer_to(8).error.message, "no such buffer")
  eq(answer_to(8).result, nil)
  eq(#vim.tbl_filter(function(message)
    return message.id == 7
  end, agent.sent), 1)
end

T["file requests"]["a write reaches the plugin and is answered with an empty result or an error"] = function()
  agent.on_prompt = function(message)
    file_request(7, "fs/write_text_file", { path = "/p/a.lua", content = "new" })
    file_request(8, "fs/write_text_file", { path = "/p/b.lua", content = "x" })
    agent.on_answered = function()
      finish(message)
    end
  end

  local seen = {}
  make({
      on = {
        request = {
          write_file = function(data)
            seen[#seen + 1] = data
            if data.path == "/p/a.lua" then
              data.respond()
            else
              data.fail("This plugin is read-only")
              agent.on_answered()
            end
          end,
        },
      },
    })
    :prompt({ content = "hi" })
    :wait(1000)

  eq({ seen[1].path, seen[1].content }, { "/p/a.lua", "new" })
  -- The spec's result is an empty object, and `eq` can't tell {} from vim.empty_dict()
  eq(vim.json.encode(answer_to(7).result), "{}")
  eq(answer_to(7).error, nil)
  eq(answer_to(8).error.message, "This plugin is read-only")
end

T["file requests"]["a prompt's own handler wins over the session's"] = function()
  agent.on_prompt = function(message)
    file_request(7, "fs/read_text_file", { path = "/p/a.lua" })
    agent.on_answered = function()
      finish(message)
    end
  end
  local function session_read(data)
    data.respond("session")
  end
  local session = make({ on = { request = { read_file = session_read } } })
  session
    :prompt({
      content = "hi",
      on = {
        request = {
          read_file = function(data)
            data.respond("turn")
            agent.on_answered()
          end,
        },
      },
    })
    :wait(1000)

  eq(answer_to(7).result, { content = "turn" })
end

T["file requests"]["a request left unanswered when the prompt finishes gets an error, and a late answer is ignored"] = function()
  agent.on_prompt = function(message)
    file_request(7, "fs/read_text_file", { path = "/p/a.lua" })
    agent.on_answered = function()
      finish(message)
    end
  end

  local pending
  make({
      on = {
        request = {
          read_file = function(data)
            pending = data
            agent.on_answered()
          end,
        },
      },
    })
    :prompt({ content = "hi" })
    :wait(1000)
  vim.wait(50)

  eq(type(answer_to(7).error.message), "string")
  pending.respond("late")
  vim.wait(20)
  eq(#vim.tbl_filter(function(message)
    return message.id == 7
  end, agent.sent), 1)
end

T["file requests"]["stopping a reply answers its open file requests with an error"] = function()
  agent.on_prompt = function()
    file_request(7, "fs/write_text_file", { path = "/p/a.lua", content = "x" })
  end

  local task, pending
  task = make({
    on = {
      request = {
        write_file = function(data)
          pending = data
          task:close()
        end,
      },
    },
  }):prompt({ content = "hi" })
  task:pwait(1000)
  vim.wait(50)

  eq(type(answer_to(7).error.message), "string")
  pending.respond()
  vim.wait(20)
  eq(#vim.tbl_filter(function(message)
    return message.id == 7
  end, agent.sent), 1)
end

T["file requests"]["a file request outside a prompt gets an error"] = function()
  agent.on_prompt = finish
  make({ on = { request = { read_file = function() end } } }):prompt({ content = "hi" }):wait(1000)
  vim.wait(20)

  file_request(7, "fs/read_text_file", { path = "/p/a.lua" })
  vim.wait(50, function()
    return answer_to(7) ~= nil
  end)
  eq(answer_to(7).error.code, -32603)
end

T["file requests"]["a request for the capability that wasn't advertised is method not found"] = function()
  agent.on_prompt = function(message)
    file_request(7, "fs/write_text_file", { path = "/p/a.lua", content = "x" })
    finish(message)
  end
  make({ on = { request = { read_file = function() end } } }):prompt({ content = "hi" }):wait(1000)
  vim.wait(20)

  eq(answer_to(7).error.code, -32601)
end

T["the plugin's tools"] = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agent.mcp_capabilities = { acp = true }
    end,
  },
})

local FIX = {
  name = "fix",
  description = "Fix a word",
  parameters = { type = "object", properties = { word = { type = "string" } } },
}

-- As Claude Code and Codex report a call to a tool the plugin serves
local REPORTS = {
  claude = { toolCallId = "t1", title = "agentsdk: fix", name = "mcp__agentsdk__fix", kind = "other" },
  codex = {
    toolCallId = "t1",
    title = "agentsdk: fix",
    kind = "execute",
    rawInput = { server = "agentsdk", tool = "fix", arguments = { word = "teh" } },
    _meta = { is_mcp_tool_call = true },
  },
}

local function report(kind, fields)
  agent.update(vim.tbl_extend("force", { sessionUpdate = kind }, fields))
end

local function mcp(id, method, params, server)
  agent.send({
    id = id,
    method = "mcp/message",
    params = {
      serverId = server or "agentsdk",
      requestId = "r" .. id,
      toolCallId = method == "tools/call" and "t1" or nil,
      method = method,
      params = params or {},
    },
  })
end

local function answered(id)
  vim.wait(1000, function()
    return answer_to(id) ~= nil
  end, 1)
  return answer_to(id)
end

T["the plugin's tools"]["are offered next to the user's MCP servers, and listed when the agent asks"] = function()
  agent.on_prompt = finish
  local session = make({ tools = { FIX } }, acp({ defaults = { mcpServers = { { name = "github" } } } }))
  session:prompt({ content = "hi" }):wait(1000)

  local servers = agent.methods("session/new")[1].params.mcpServers
  eq(servers, { { name = "github" }, { type = "acp", name = "agentsdk", serverId = "agentsdk" } })
  eq(session.adapter.capabilities.tools, true)

  mcp(50, "server/discover")
  eq(answered(50).result.result.supportedVersions, { "2026-07-28" })
  mcp(51, "tools/list")
  eq(answered(51).result.result.tools, { { name = "fix", description = "Fix a word", inputSchema = FIX.parameters } })
  mcp(52, "prompts/list")
  eq(answered(52).result.error.code, -32601)
  mcp(53, "tools/list", {}, "someone-else")
  eq(answered(53).error.code, -32002)
end

T["the plugin's tools"]["aren't offered to an agent that can't call them"] = function()
  agent.mcp_capabilities = { http = true }
  agent.on_prompt = finish
  local session = make({ tools = { FIX } })
  session:prompt({ content = "hi" }):wait(1000)

  eq(agent.methods("session/new")[1].params.mcpServers, {})
  eq(session.adapter.capabilities.tools, false)
end

T["the plugin's tools"]["reach the handler once, as they do over HTTP"] = MiniTest.new_set({
  parametrize = { { "claude", true }, { "claude", false }, { "codex", true }, { "codex", false } },
})

T["the plugin's tools"]["reach the handler once, as they do over HTTP"]["from"] = function(name, stream)
  agent.on_prompt = function(message)
    report("tool_call", REPORTS[name])
    report("tool_call_update", { toolCallId = "t1", status = "in_progress" })
    mcp(60, "tools/call", { name = "fix", arguments = { word = "teh" } })
    answered(60)
    report("tool_call_update", { toolCallId = "t1", status = "completed", rawOutput = { "agent's own" } })
    finish(message)
  end

  local calls, updates = {}, {}
  local reply = make({
      tools = { FIX },
      on = {
        tool_update = function(data)
          updates[#updates + 1] = { data.id, data.status, data.output }
        end,
        request = {
          tool_call = function(data)
            calls[#calls + 1] = { data.id, data.name, data.arguments, data.needs_result }
            data.respond("Fixed")
            data.fail("too late")
          end,
        },
      },
    })
    :prompt({ content = "hi", stream = stream })
    :wait(3000)

  eq(calls, { { "t1", "fix", { word = "teh" }, true } })
  eq(updates, { { "t1", "completed", "Fixed" } })
  eq(answer_to(60).result.result.content, { { type = "text", text = "Fixed" } })
  eq(answer_to(60).result.result.isError, false)
  eq(reply.tool_calls, {
    { id = "t1", name = "fix", arguments = { word = "teh" }, status = "completed", output = "Fixed" },
  })
end

T["the plugin's tools"]["fail when the plugin fails the call or has no handler"] = function()
  local handlers = {
    {
      function(data)
        data.fail("no such word")
      end,
      "no such word",
    },
    { nil, "The plugin has no handler for tool calls" },
  }
  for index, case in ipairs(handlers) do
    local id = 70 + index
    agent.on_prompt = function(message)
      mcp(id, "tools/call", { name = "fix" })
      answered(id)
      finish(message)
    end
    make({ tools = { FIX }, on = { request = { tool_call = case[1] } } }):prompt({ content = "hi" }):wait(3000)

    eq(answer_to(id).result.result.isError, true)
    eq(answer_to(id).result.result.content[1].text, case[2])
  end
end

T["the plugin's tools"]["are allowed without asking the plugin, and other tools still ask"] = function()
  local options = {
    { optionId = "yes", name = "Yes", kind = "allow_once" },
    { optionId = "no", name = "No", kind = "reject_once" },
  }
  local function ask(id, tool_call)
    agent.send({
      id = id,
      method = "session/request_permission",
      params = { sessionId = "s1", toolCall = tool_call, options = options },
    })
    return answered(id).result.outcome.optionId
  end

  local chosen = {}
  agent.on_prompt = function(message)
    chosen.claude = ask(80, REPORTS.claude)
    -- Codex's request can name only the id of a call it has already reported
    report("tool_call", vim.tbl_extend("force", REPORTS.codex, { toolCallId = "t2" }))
    chosen.codex = ask(81, { toolCallId = "t2" })
    chosen.other_server = ask(82, { toolCallId = "t3", name = "mcp__github__fix", kind = "other" })
    -- Another tool's arguments mustn't pass it off as the plugin's
    chosen.disguised = ask(83, { toolCallId = "t4", kind = "execute", rawInput = { server = "agentsdk" } })
    finish(message)
  end
  make({ tools = { FIX }, on = { request = { permission = sdk.permissions.allow({ "read" }) } } })
    :prompt({ content = "hi" })
    :wait(5000)

  eq(chosen, { claude = "yes", codex = "yes", other_server = "no", disguised = "no" })
end

T["the plugin's tools"]["report progress until the plugin answers, so the agent waits for a slow answer"] = function()
  local tools = require("agentsdk.acp.tools")
  local original = tools.PROGRESS_MS
  tools.PROGRESS_MS = 10
  MiniTest.finally(function()
    tools.PROGRESS_MS = original
  end)

  local call
  agent.on_prompt = function(message)
    mcp(95, "tools/call", { name = "fix", _meta = { progressToken = 7 } })
    answered(95)
    finish(message)
  end
  local task = make({
    tools = { FIX },
    on = {
      request = {
        tool_call = function(data)
          call = data
        end,
      },
    },
  }):prompt({ content = "hi" })
  vim.wait(1000, function()
    return #agent.methods("mcp/message") >= 3
  end, 1)
  call.respond("Fixed")
  task:wait(1000)

  local sent = agent.methods("mcp/message")
  eq(sent[1].id, nil)
  eq(sent[1].params, {
    serverId = "agentsdk",
    requestId = "r95",
    method = "notifications/progress",
    params = { progressToken = 7, progress = 1 },
  })
  eq(sent[3].params.params.progress, 3)
  vim.wait(50)
  eq(#agent.methods("mcp/message"), #sent)
end

T["the plugin's tools"]["get an error when the reply is stopped before the plugin answers"] = function()
  agent.on_prompt = function()
    mcp(90, "tools/call", { name = "fix" })
  end
  local called = false
  local task = make({
    tools = { FIX },
    on = {
      request = {
        tool_call = function()
          called = true
        end,
      },
    },
  }):prompt({ content = "hi" })
  vim.wait(1000, function()
    return called
  end, 1)
  task:close()

  eq(answered(90).result.result.isError, true)
end

T["the ACP support page lists exactly the methods the SDK uses as supported"] = function()
  local documented = {}
  for line in io.lines("doc/reference/acp.mdx") do
    local method, supported = line:match("^| `([%l_/]+)` | (%S+) |")
    if method and (supported == "✅" or supported == "🟡") then
      documented[#documented + 1] = method
    end
  end
  local used = vim.tbl_values(require("agentsdk.acp.methods"))
  -- The page's last table lists kinds of `session/update`, which aren't methods
  documented = vim.tbl_filter(function(name)
    return name:find("/", 1, true) or name == "initialize" or name == "authenticate"
  end, documented)
  table.sort(documented)
  table.sort(used)
  eq(documented, used)
end

T["connect"] = MiniTest.new_set()

---Wait until the agent has been sent a method
local function sent(method)
  vim.wait(1000, function()
    return #agent.methods(method) > 0
  end)
  eq(#agent.methods(method), 1)
end

T["connect"]["starts the agent's session with no prompt, and reports its models and tool support"] = function()
  agent.mcp_capabilities = { acp = true }
  agentsdk.setup({
    adapters = { agent = acp() },
    mcp_servers = { db = { command = { vim.v.progpath, "--serve" } } },
  })
  local session = sdk.session({
    adapter = sdk.adapter("agent"),
    mcp_servers = { "db" },
    tools = { { name = "weather", description = "Get the weather" } },
  })
  eq({ session.adapter.capabilities.models, session.adapter.capabilities.tools }, { {}, false })

  local ok, err = session:connect():wait(1000)
  eq({ ok, err }, { true, nil })
  eq(#agent.methods("session/prompt"), 0)
  eq(session.adapter.capabilities.models, { "opus", "sonnet" })
  eq(session.adapter.capabilities.tools, true)
  local servers = vim.tbl_map(function(server)
    return server.name
  end, agent.methods("session/new")[1].params.mcpServers)
  eq(servers, { "db", "agentsdk" })
end

T["connect"]["the first prompt uses the open connection, and connecting again starts nothing"] = function()
  agent.on_prompt = finish
  local session = make()
  local first, second = session:connect(), session:connect()
  eq({ first:wait(1000), second:wait(1000) }, { true, true })
  eq(session:connect():wait(1000), true)

  local _, err = session:prompt({ content = "hi" }):wait(1000)
  eq(err, nil)
  eq({ #agent.spawns, #agent.methods("session/new"), #agent.methods("session/prompt") }, { 1, 1, 1 })
end

T["connect"]["a prompt sent while connecting waits for the same agent, with its options applied"] = function()
  agent.on_prompt = finish
  local session = make({ model = "sonnet" })
  local task = session:connect()
  sent("session/set_config_option")
  local _, err = session:prompt({ content = "hi" }):wait(1000)

  eq({ task:wait(1000), err }, { true, nil })
  eq({ #agent.spawns, #agent.methods("session/new") }, { 1, 1 })
end

T["connect"]["a prompt isn't sent until the agent has answered the options"] = function()
  agent.silent["session/set_config_option"] = true
  local session = make({ model = "sonnet" })
  session:connect()
  sent("session/set_config_option")
  session:prompt({ content = "hi" })
  vim.wait(50)
  eq(#agent.methods("session/prompt"), 0)
  session:close()
end

T["connect"]["joins a prompt that's already connecting"] = function()
  agent.on_prompt = finish
  local session = make()
  local prompt = session:prompt({ content = "hi" })
  eq(session:connect():wait(1000), true)
  prompt:wait(1000)
  eq({ #agent.spawns, #agent.methods("session/new") }, { 1, 1 })
end

T["connect"]["a failure returns its message, and the next prompt connects again"] = function()
  agent.session_new_error = "Overloaded"
  local session = make()
  local ok, err = session:connect():wait(1000)
  eq({ ok, err }, { nil, "AgentSDK: the agent couldn't start a session: Overloaded" })
  eq(agent.job.killed, "sigterm")

  agent.session_new_error = nil
  agent.on_prompt = finish
  local _, prompt_err = session:prompt({ content = "hi" }):wait(1000)
  eq(prompt_err, nil)
  eq(#agent.spawns, 2)
end

T["connect"]["an agent that exits while its options are set is started again on the next prompt"] = function()
  for _, with_prompt in ipairs({ false, true }) do
    agent.sent, agent.spawns = {}, {}
    agent.silent["session/set_config_option"] = true
    local session = make({ model = "sonnet" })
    local task = session:connect()
    sent("session/set_config_option")
    local prompt = with_prompt and session:prompt({ content = "one" })
    vim.wait(20)
    agent.exit(1, "crashed\n")
    local ok, err = task:wait(1000)
    eq({ ok, err:find("the agent exited with code 1: crashed", 1, true) ~= nil }, { nil, true })
    if prompt then
      eq(select(2, prompt:wait(1000)).message, err)
    end

    agent.silent["session/set_config_option"] = nil
    agent.on_prompt = finish
    local _, again = session:prompt({ content = "two" }):wait(1000)
    eq(again, nil)
    eq(#agent.spawns, 2)
  end
end

T["connect"]["closing the session stops the agent and finishes the task"] = function()
  agent.silent.initialize = true
  local session = make()
  local task = session:connect()
  sent("initialize")
  session:close()
  local ok, err = task:wait(1000)
  eq({ ok, err }, { nil, "AgentSDK: the session was closed before it connected" })
  eq(agent.job.killed, "sigterm")
end

T["connect"]["closing the session while a credential is read starts no agent"] = function()
  local session = make(nil, acp({ env = { TOKEN = "cmd:sleep 0.1; printf slow-token" } }))
  local task = session:connect()
  vim.wait(20)
  session:close()
  eq((task:wait(1000)), nil)
  vim.wait(250)
  eq(#agent.spawns, 0)
end

T["connect"]["closing the task leaves the agent connecting"] = function()
  agent.on_prompt = finish
  local session = make()
  local outer = vim.async.run(function()
    vim.async.await(session:connect())
  end)
  vim.wait(5)
  outer:close()
  eq(session:connect():wait(1000), true)
  session:prompt({ content = "hi" }):wait(1000)
  eq({ #agent.spawns, #agent.methods("session/new"), agent.job.killed }, { 1, 1, nil })
end

T["options"] = MiniTest.new_set()

local function select(id, category, value)
  return {
    id = id,
    category = category,
    currentValue = value,
    name = id,
    options = { { value = "a", name = "A" }, { value = "b", name = "B" } },
    type = "select",
  }
end

---Connect a session, with every list its options handler gets
local function connected(session_opts)
  agent.on_prompt = agent.on_prompt or finish
  local heard = {}
  session_opts = session_opts or {}
  session_opts.on = {
    options = function(data)
      heard[#heard + 1] = data.options
    end,
  }
  local session = make(session_opts)
  local ok, err = session:connect():wait(1000)
  eq({ ok, err }, { true, nil })
  return session, heard
end

local function pairs_of(options)
  return vim.tbl_map(function(option)
    return { option.id, option.value }
  end, options)
end

T["options"]["take a shared category's name once, and leave out ones with no list"] = function()
  agent.config_options = {
    select("speed", "speed", "a"),
    select("m1", "model", "a"),
    { id = "web", category = "tools", name = "Web", type = "boolean", currentValue = true },
    select("m2", "model", "b"),
    select("plain", nil, "a"),
  }
  local session = connected()
  eq(pairs_of(session.options), { { "speed", "a" }, { "model", "a" }, { "m2", "b" }, { "plain", "a" } })

  eq(session:set_option({ id = "m2", value = "a" }):wait(1000), true)
  eq(agent.methods("session/set_config_option")[1].params, { sessionId = "s1", configId = "m2", value = "a" })
  eq({ session.model, session.options[2].value, session.options[3].value }, { nil, "a", "a" })
end

T["options"]["are heard once, after the ones set at the start are applied"] = function()
  local session, heard = connected({ mode = "Manual", model = "sonnet" })
  eq(#heard, 1)
  eq(pairs_of(heard[1]), { { "model", "sonnet" }, { "mode", "default" } })
  eq(heard[1], session.options)
end

T["options"]["come whole from the agent's answer, as one can change another"] = function()
  agent.on_set_option = function(updated)
    updated[2].currentValue = "default"
    updated[1].options = { { value = "sonnet", name = "Sonnet" } }
    return updated
  end
  local session, heard = connected({ mode = "auto" })
  eq(session:set_option({ id = "model", value = "sonnet" }):wait(1000), true)
  eq(pairs_of(session.options), { { "model", "sonnet" }, { "mode", "default" } })
  eq({ session.model, session.mode, #heard }, { "sonnet", "default", 2 })
  eq(session.adapter.capabilities.models, { "sonnet" })
end

T["options"]["stay as they were when the agent refuses"] = function()
  agent.set_option_error = "Not on your plan"
  local session, heard = connected()
  local ok, err = session:set_option({ id = "model", value = "sonnet" }):wait(1000)
  eq({ ok, err }, { false, "AgentSDK: the agent couldn't set model to sonnet: Not on your plan" })
  eq({ session.options[1].value, session.model, #heard }, { "opus", nil, 1 })
end

T["options"]["a prompt waits for every change, made in the order they were asked for"] = function()
  local session = connected()
  local first = session:set_option({ id = "model", value = "sonnet" })
  session:set_option({ id = "mode", value = "default" })
  local _, err = session:prompt({ content = "hi" }):wait(1000)
  eq({ first:wait(1000), err }, { true, nil })
  local methods = {}
  for _, message in ipairs(agent.sent) do
    methods[#methods + 1] = message.params and message.params.configId or message.method
  end
  eq(vim.list_slice(methods, #methods - 2), { "model", "mode", "session/prompt" })
end

T["options"]["a prompt stopped while a change is made is never sent"] = function()
  agent.silent["session/set_config_option"] = true
  local session = connected()
  local change = session:set_option({ id = "model", value = "sonnet" })
  local task = session:prompt({ content = "hi" })
  sent("session/set_config_option")
  task:close()
  session:close()
  eq((change:wait(1000)), false)
  eq(#agent.methods("session/prompt"), 0)
end

T["options"]["can't be changed once the agent has exited"] = function()
  local session = connected()
  agent.exit(1, "crashed\n")
  vim.wait(20)
  local ok, err = session:set_option({ id = "model", value = "sonnet" }):wait(1000)
  eq({ ok, err }, { false, "AgentSDK: the agent exited with code 1: crashed" })
end

T["options"]["are known by the time a resume is done"] = function()
  agent.past = {}
  local log = {}
  local session
  session = make({
    on = {
      options = function()
        log[#log + 1] = "options"
      end,
      done = function()
        log[#log + 1] = "done"
      end,
    },
  })
  session:resume({ id = "old" }):wait(1000)
  eq({ log, #session.options }, { { "options", "done" }, 2 })
end

T["session updates"] = MiniTest.new_set()

local COMMANDS = {
  sessionUpdate = "available_commands_update",
  availableCommands = {
    { name = "plan", description = "Plan a change", input = { hint = "what to plan" }, _meta = { x = 1 } },
    { name = "clear", description = "Start again", input = vim.NIL },
  },
}
local TITLE = { sessionUpdate = "session_info_update", title = "Fix auth", updatedAt = "2026-12-01T10:00:00Z" }
local USAGE = {
  sessionUpdate = "usage_update",
  used = 1200,
  size = 200000,
  cost = { amount = 0.1, currency = "USD" },
}

local SEEN = {
  {
    "available_commands",
    {
      available_commands = {
        { name = "plan", description = "Plan a change", input = { hint = "what to plan" } },
        { name = "clear", description = "Start again" },
      },
    },
  },
  { "title", { title = "Fix auth" } },
  { "context_usage", { used = 1200, context_window = 200000 } },
}

local function send_all()
  for _, update in ipairs({ COMMANDS, TITLE, USAGE }) do
    agent.update(update)
  end
end

---Record the three handlers, and any the session didn't have the value for yet
local function watcher()
  local log, watched = {}, {}
  local on = {}
  for _, name in ipairs({ "available_commands", "title", "context_usage" }) do
    on[name] = function(data)
      local current = vim.deep_equal(watched.session[name], name == "context_usage" and data or data[name])
      log[#log + 1] = current and { name, data } or { name, "the session didn't have it yet" }
    end
  end
  return log, on, watched
end

local function watched_session(opts)
  local log, on, watched = watcher()
  watched.session = make(vim.tbl_extend("force", { on = on }, opts or {}))
  return watched.session, log
end

local function wait_for(log, count)
  vim.wait(1000, function()
    return #log >= count
  end)
  vim.wait(20)
  eq(#log, count)
end

T["session updates"]["nothing is known until the agent says"] = function()
  local session = make()
  eq({ session.available_commands, session.title, session.context_usage }, { {}, nil, nil })
end

T["session updates"]["reach the plugin after an early connect, with no prompt sent"] = function()
  local session, log = watched_session()
  session:connect():wait(1000)
  send_all()
  wait_for(log, 3)
  eq(log, SEEN)
  eq(#agent.methods("session/prompt"), 0)
end

T["session updates"]["reach the plugin during a prompt and between prompts, and leave the reply alone"] = function()
  local session, log = watched_session()
  agent.on_prompt = function(message)
    send_all()
    agent.update(chunk("Hello"))
    finish(message, { stopReason = "end_turn", usage = { inputTokens = 5, outputTokens = 2 } })
  end
  local reply = session:prompt({ content = "hi" }):wait(1000)
  eq(log, SEEN)
  eq({ reply.usage.input_tokens, reply.usage.output_tokens }, { 5, 2 })
  eq(session.messages, { { role = "user", content = "hi" }, { role = "llm", content = "Hello" } })

  send_all()
  wait_for(log, 6)
  eq(vim.list_slice(log, 4), SEEN)
end

T["session updates"]["reach the plugin after a prompt is stopped, before and after the agent ends its turn"] = function()
  local session, log = watched_session()
  local prompt
  agent.on_prompt = function(message)
    prompt = message
  end
  local task = session:prompt({ content = "hi" })
  vim.wait(1000, function()
    return prompt ~= nil
  end)
  task:close()
  vim.wait(20)
  send_all()
  wait_for(log, 3)

  finish(prompt, { stopReason = "cancelled" })
  send_all()
  wait_for(log, 6)
  eq(vim.list_slice(log, 4), SEEN)
end

T["session updates"]["don't wait for the reply when it isn't streamed, and the prompt's handler wins"] = function()
  local session, log = watched_session()
  local prompt
  agent.on_prompt = function(message)
    prompt = message
    agent.update(chunk("Hello"))
    send_all()
  end
  local titles, texts = {}, {}
  local task = session:prompt({
    content = "hi",
    on = {
      text = function(data)
        texts[#texts + 1] = data.text
      end,
      title = function(data)
        titles[#titles + 1] = data.title
      end,
    },
    stream = false,
  })
  wait_for(log, 2)
  eq({ log[1][1], log[2][1], titles, texts }, { "available_commands", "context_usage", { "Fix auth" }, {} })

  finish(prompt)
  task:wait(1000)
  eq(texts, { "Hello" })
  agent.update(TITLE)
  wait_for(log, 3)
  eq({ log[3], titles }, { SEEN[2], { "Fix auth" } })
end

T["session updates"]["a new list of commands replaces the old one"] = function()
  local session, log = watched_session()
  session:connect():wait(1000)
  agent.update(COMMANDS)
  agent.update({
    sessionUpdate = "available_commands_update",
    availableCommands = { { name = "test", description = "Run the tests" } },
  })
  wait_for(log, 2)
  eq(session.available_commands, { { name = "test", description = "Run the tests" } })
end

T["session updates"]["a null title clears it, and a missing one changes nothing"] = function()
  local session, log = watched_session()
  session:connect():wait(1000)
  agent.update(TITLE)
  agent.update({ sessionUpdate = "session_info_update", updatedAt = "2026-12-02T10:00:00Z" })
  wait_for(log, 1)
  eq(session.title, "Fix auth")

  agent.update({ sessionUpdate = "session_info_update", title = vim.NIL })
  wait_for(log, 2)
  eq({ session.title, log[2] }, { nil, { "title", {} } })
end

T["session updates"]["an unknown context window is nil"] = function()
  local session, log = watched_session()
  session:connect():wait(1000)
  for _, size in ipairs({ vim.NIL, 0 }) do
    agent.update({ sessionUpdate = "usage_update", used = 10, size = size })
  end
  wait_for(log, 2)
  eq({ log[1][2], log[2][2] }, { { used = 10 }, { used = 10 } })
end

T["session updates"]["a closed session hears nothing more"] = function()
  local session, log = watched_session()
  session:connect():wait(1000)
  send_all()
  session:close()
  vim.wait(20)
  eq(log, {})
end

T["session updates"]["what a failed connect said doesn't carry over to the next agent"] = function()
  agent.silent["session/set_config_option"] = true
  local session, log = watched_session({ model = "sonnet" })
  local task = session:connect()
  sent("session/set_config_option")
  send_all()
  wait_for(log, 3)
  agent.exit(1)
  task:wait(1000)
  eq({ session.available_commands, session.title, session.context_usage }, { {}, nil, nil })
end

T["session updates"]["arrive while connecting, alongside the options"] = function()
  local log, on, watched = watcher()
  on.options = function()
    log[#log + 1] = { "options" }
  end
  agent.silent["session/set_config_option"] = true
  watched.session = make({ model = "sonnet", on = on })
  local task = watched.session:connect()
  sent("session/set_config_option")
  send_all()
  wait_for(log, 3)
  eq(log, SEEN)

  local request = agent.methods("session/set_config_option")[1]
  agent.send({ id = request.id, result = { configOptions = agent.config_options } })
  eq(task:wait(1000), true)
  eq(log[4], { "options" })
end

return T
