local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local test = require("agentsdk.test")

local eq = MiniTest.expect.equality

local function text(s)
  return { type = "text", text = s }
end

local DONE = { type = "done" }

local function tool_call(id)
  return { type = "tool_call", id = id, name = "read_file", arguments = { path = id .. ".lua" } }
end

local function make(opts, session_opts)
  local scripted = test.adapter(opts)
  agentsdk.setup({ adapters = { scripted = scripted } })
  session_opts = session_opts or {}
  session_opts.adapter = sdk.adapter("scripted")
  return scripted, sdk.session(session_opts)
end

local group

-- Records every AgentSDK User event as { pattern, data }
local function listen()
  local log = {}
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentSDK*",
    callback = function(args)
      log[#log + 1] = { args.match, args.data }
    end,
  })
  return log
end

local function patterns(log)
  return vim.tbl_map(function(entry)
    return entry[1]
  end, log)
end

local function sorted_keys(t)
  local keys = vim.tbl_keys(t)
  table.sort(keys)
  return keys
end

local function has_function(value)
  if type(value) == "function" then
    return true
  end
  if type(value) == "table" then
    for _, item in pairs(value) do
      if has_function(item) then
        return true
      end
    end
  end
  return false
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agentsdk.setup({ adapters = {} })
      group = vim.api.nvim_create_augroup("agentsdk_test_events", { clear = true })
    end,
    post_case = function()
      vim.api.nvim_del_augroup_by_id(group)
    end,
  },
})

T["a prompt fires Prompt then Done with the reply"] = function()
  local log = listen()
  local _, session = make({ model = "m1", replies = { { text("hi"), DONE } } })
  local reply = session:prompt({ content = "hello" }):wait(1000)

  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKDone" })
  eq(log[1][2].prompt, "hello")
  eq(log[2][2].reply, reply)
  eq(log[1][2].session, session.id)
  eq(log[1][2].adapter, { name = "scripted", type = "http", model = "m1" })
end

T["ask fires Prompt and the error fires Error"] = function()
  local log = listen()
  local _, session = make({ replies = { { { type = "error", message = "overloaded" } } } })
  local reply, err
  vim.async
    .run(function()
      reply, err = session:ask({ content = "hello" })
    end)
    :wait(1000)

  eq(reply, nil)
  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKError" })
  eq(log[2][2].message, err.message)
  eq(log[2][2].prompt, "hello")
end

T["closing the task fires Error with cancelled"] = function()
  local log = listen()
  local _, session = make({ replies = { { text("1"), text("2"), text("3"), DONE } } })
  local task
  task = session:prompt({ content = "hi", on = {
    text = function()
      task:close()
    end,
  } })
  task:pwait(1000)
  vim.wait(50)

  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKError" })
  eq(log[2][2].cancelled, true)
  eq(log[2][2].prompt, "hi")
end

T["closing the task before the request starts still fires Prompt then Error"] = function()
  local log = listen()
  local _, session = make({ replies = { { text("1"), DONE } } })
  session:prompt({ content = "hi" }):close()
  vim.wait(50)

  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKError" })
  eq(log[2][2].cancelled, true)
end

T["session:close mid-reply fires Error with cancelled"] = function()
  local log = listen()
  local _, session = make({ replies = { { text("1"), text("2"), DONE } } })
  session
    :prompt({ content = "hi", on = {
      text = function()
        session:close()
      end,
    } })
    :wait(1000)
  vim.wait(50)

  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKError" })
  eq(log[2][2].cancelled, true)
end

T["ToolCall fires once per call in handler order, with no functions"] = function()
  local log = listen()
  local seen = {}
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentSDKToolCall",
    callback = function(args)
      seen[#seen + 1] = "event:" .. args.data.id
    end,
  })
  local _, session = make({
    replies = { { text("a"), tool_call("a"), text("b"), tool_call("b"), DONE }, { text("ok"), DONE } },
  }, {
    on = {
      text = function(event)
        seen[#seen + 1] = "text:" .. event.text
      end,
      request = {
        tool_call = function(call)
          seen[#seen + 1] = "handler:" .. call.id
          call.respond("x")
        end,
      },
    },
  })
  session:prompt({ content = "go" }):wait(1000)

  eq(seen, { "text:a", "event:a", "handler:a", "text:b", "event:b", "handler:b", "text:ok" })
  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKToolCall", "AgentSDKToolCall", "AgentSDKDone" })
  local data = log[2][2]
  eq(data.id, "a")
  eq(data.name, "read_file")
  eq(data.arguments, { path = "a.lua" })
  eq(data.needs_result, true)
  eq(data.respond, nil)
  eq(data.fail, nil)
  eq(data.type, nil)
  for _, entry in ipairs(log) do
    eq(has_function(entry[2]), false)
  end
end

T["ToolCall fires when the held events are delivered without streaming"] = function()
  local log = listen()
  local order = {}
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentSDKToolCall",
    callback = function()
      order[#order + 1] = "event"
    end,
  })
  local _, session = make({ replies = { { text("a"), tool_call("a"), DONE }, { text("ok"), DONE } } }, {
    on = {
      text = function()
        order[#order + 1] = "text"
      end,
      request = {
        tool_call = function(call)
          order[#order + 1] = "handler"
          call.respond("x")
        end,
      },
    },
  })
  session:prompt({ content = "go", stream = false }):wait(1000)

  eq(order, { "text", "event", "handler", "text" })
  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKToolCall", "AgentSDKDone" })
end

T["events fire with no handlers, and a failed tool call still fires"] = function()
  local log = listen()
  local _, session = make({ replies = { { tool_call("a"), DONE }, { text("ok"), DONE } } })
  session:prompt({ content = "go" }):wait(1000)
  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKToolCall", "AgentSDKDone" })
end

T["listeners don't change what handlers receive"] = function()
  local function run(with_listener)
    if with_listener then
      vim.api.nvim_create_autocmd("User", {
        group = group,
        pattern = "AgentSDK*",
        callback = function(args)
          args.data.prompt = "changed"
          if args.data.reply then
            args.data.reply.text = "changed"
          end
          args.data.arguments = nil
        end,
      })
    end
    local received = {}
    local function record(kind)
      return function(event)
        local copy = vim.deepcopy(event)
        if type(copy) == "table" then
          copy.respond, copy.fail = nil, nil
        end
        received[#received + 1] = { kind, copy }
        if kind == "tool_call" then
          event.respond("x")
        end
      end
    end
    local _, session = make({
      replies = {
        { text("a"), tool_call("a"), DONE },
        { text("b"), DONE },
        { { type = "error", message = "boom" } },
      },
    }, {
      on = {
        text = record("text"),
        tool_update = record("tool_update"),
        done = record("done"),
        error = record("error"),
        request = { tool_call = record("tool_call") },
      },
    })
    session:prompt({ content = "one" }):wait(1000)
    session:prompt({ content = "two" }):wait(1000)
    return received
  end

  local without = run(false)
  local with = run(true)
  eq(with, without)
end

T["http and acp fire the same patterns and fields"] = function()
  -- An HTTP adapter sends the tool result back in a second request. An ACP agent runs the tool itself
  local scripts = {
    http = { { text("a"), tool_call("a"), DONE }, { DONE }, { { type = "error", message = "x" } } },
    acp = { { text("a"), tool_call("a"), DONE }, { { type = "error", message = "x" } } },
  }
  local function run(kind)
    local log = listen()
    local _, session = make({ type = kind, replies = scripts[kind] }, {
      on = {
        request = {
          tool_call = function(call)
            call.respond("x")
          end,
        },
      },
    })
    session:prompt({ content = "one" }):wait(1000)
    session:prompt({ content = "two" }):wait(1000)
    local shape = {}
    for _, entry in ipairs(log) do
      local data = vim.deepcopy(entry[2])
      data.session = nil
      data.adapter.type = nil
      data.needs_result = nil
      if data.reply then
        -- An answered HTTP call carries its output and status; an ACP agent reports its own
        data.reply.tool_calls = vim.tbl_map(function(call)
          return { id = call.id, name = call.name, arguments = call.arguments }
        end, data.reply.tool_calls)
      end
      shape[#shape + 1] = { entry[1], sorted_keys(data), data }
    end
    vim.api.nvim_clear_autocmds({ group = group })
    return shape
  end

  local http = run("http")
  local acp = run("acp")
  eq(#http, #acp)
  eq(acp, http)
end

T["two sessions fire different session ids and their own adapter"] = function()
  local log = listen()
  local first_adapter = test.adapter({ model = "a", replies = { { text("1"), DONE } } })
  local second_adapter = test.adapter({ type = "acp", model = "b", replies = { { text("2"), DONE } } })
  agentsdk.setup({ adapters = { first = first_adapter, second = second_adapter } })
  local first = sdk.session({ adapter = sdk.adapter("first") })
  local second = sdk.session({ adapter = sdk.adapter("second") })

  local a = first:prompt({ content = "x" })
  local b = second:prompt({ content = "y" })
  a:wait(1000)
  b:wait(1000)

  local by_session = {}
  for _, entry in ipairs(log) do
    local data = entry[2]
    by_session[data.session] = by_session[data.session] or { adapter = data.adapter, patterns = {} }
    table.insert(by_session[data.session].patterns, entry[1])
  end

  MiniTest.expect.no_equality(first.id, second.id)
  eq(by_session[first.id].adapter, { name = "first", type = "http", model = "a" })
  eq(by_session[second.id].adapter, { name = "second", type = "acp", model = "b" })
  eq(by_session[first.id].patterns, { "AgentSDKPrompt", "AgentSDKDone" })
  eq(by_session[second.id].patterns, { "AgentSDKPrompt", "AgentSDKDone" })
end

T["a throwing listener doesn't stop the reply or later events"] = function()
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "AgentSDK*",
    callback = function()
      error("listener broke")
    end,
  })
  local log = listen()
  local _, session = make({ replies = { { text("a"), tool_call("a"), DONE }, { text("ok"), DONE } } }, {
    on = {
      request = {
        tool_call = function(call)
          call.respond("x")
        end,
      },
    },
  })
  -- :silent! keeps the listener's expected error out of the test output
  local ok, result
  _G.agentsdk_test_prompt = function()
    ok, result = pcall(function()
      return session:prompt({ content = "go" }):wait(1000)
    end)
  end
  vim.cmd("silent! lua _G.agentsdk_test_prompt()")
  _G.agentsdk_test_prompt = nil

  eq(ok, true)
  eq(result.text, "aok")
  eq(patterns(log), { "AgentSDKPrompt", "AgentSDKToolCall", "AgentSDKDone" })
end

return T
