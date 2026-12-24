local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local test = require("agentsdk.test")
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local function text(s)
  return { type = "text", text = s }
end

local DONE = { type = "done" }

local function make(opts, session_opts)
  local scripted = test.adapter(opts)
  agentsdk.setup({ adapters = { scripted = scripted } })
  session_opts = session_opts or {}
  session_opts.adapter = sdk.adapter("scripted")
  return scripted, sdk.session(session_opts)
end

local function recorder(types)
  local log = {}
  local on = { request = {} }
  for _, kind in ipairs(types) do
    local handlers = kind == "tool_call" and on.request or on
    handlers[kind] = function(event)
      log[#log + 1] = { kind, event }
    end
  end
  return log, on
end

local function kinds(log)
  return vim.tbl_map(function(entry)
    return entry[1]
  end, log)
end

local permission_request = {
  type = "permission_request",
  tool_call = { id = "t", kind = "execute" },
  options = { { id = "allow", name = "Allow", kind = "allow_once" } },
}

local function many_texts()
  return { text("1"), text("2"), text("3"), text("4"), DONE }
end

local ALL = { "text", "reasoning", "tool_call", "usage", "done", "error" }

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      agentsdk.setup({ adapters = {} })
    end,
  },
})

T["nothing is requested until the first prompt"] = function()
  local scripted = make({ replies = { { text("a"), DONE } } })
  vim.wait(20)
  eq(#scripted.requests, 0)
end

T["streams text then done with the full reply"] = function()
  local _, session = make({ replies = { { text("Hel"), text("lo"), DONE } } })
  local log, on = recorder({ "text", "done" })
  local reply, err = session:prompt({ content = "hi", on = on }):wait(1000)

  eq(kinds(log), { "text", "text", "done" })
  eq(log[1][2].text, "Hel")
  eq(log[2][2].text, "lo")
  eq(log[3][2].text, "Hello")
  eq(reply.text, "Hello")
  eq(err, nil)
end

T["needs_result is true on http and false on acp"] = function()
  for type_, expected in pairs({ http = true, acp = false }) do
    local _, session = make({
      type = type_,
      replies = { { { type = "tool_call", id = "t" }, DONE }, { text("after"), DONE } },
    })
    local seen
    session
      :prompt({
        content = "hi",
        on = {
          request = {
            tool_call = function(call)
              seen = call
              call.respond("result")
            end,
          },
        },
      })
      :wait(1000)
    eq(seen.needs_result, expected)
  end
end

T["stream = false holds events until the reply is complete"] = function()
  local _, session = make({
    type = "acp",
    replies = {
      {
        text("a"),
        { type = "reasoning", text = "r" },
        permission_request,
        { type = "usage", input = 1 },
        text("b"),
        DONE,
      },
    },
  })
  local log, on = recorder(ALL)
  local delivered_at_permission
  on.request.permission = function(request)
    delivered_at_permission = #log
    request.respond("allow")
  end
  session:prompt({ content = "hi", stream = false, on = on }):wait(1000)

  eq(delivered_at_permission, 0)
  eq(kinds(log), { "text", "reasoning", "usage", "text", "done" })
  eq(log[5][2].text, "ab")
end

T["stream = false ending in error delivers only error"] = function()
  local _, session = make({ replies = { { text("a"), { type = "error", message = "bad" } } } })
  local log, on = recorder(ALL)
  local reply, err = session:prompt({ content = "hi", stream = false, on = on }):wait(1000)
  eq(kinds(log), { "error" })
  eq(reply, nil)
  eq(err.message, "bad")
end

T["a scripted error reaches the handler and leaves history unchanged"] = function()
  local _, session = make({ replies = { { text("a"), { type = "error", message = "bad" } } } })
  local log, on = recorder(ALL)
  local reply, err = session:prompt({ content = "hi", on = on }):wait(1000)
  eq(kinds(log), { "text", "error" })
  eq(log[2][2].message, "bad")
  eq(reply, nil)
  eq(err.message, "bad")
  eq(session.messages, {})
end

T["an error carries the prompt so the plugin can send it again"] = function()
  local _, session = make({ replies = { { { type = "error", message = "bad" } }, { text("ok"), DONE } } })
  local blocks = { text("hi"), text("there") }
  local _, err = session:prompt({ content = blocks }):wait(1000)
  eq(err.prompt, blocks)

  local reply = session:prompt({ content = err.prompt }):wait(1000)
  eq(reply.text, "ok")
  eq(session.messages[1], { role = "user", content = blocks })
end

T["a stopped reply carries the prompt"] = function()
  local _, session = make({ replies = { many_texts() } })
  local stopped
  local task = session:prompt({ content = "hi", on = {
    error = function(event)
      stopped = event
    end,
  } })
  task:close()
  task:pwait(1000)
  vim.wait(50)
  eq(stopped.cancelled, true)
  eq(stopped.prompt, "hi")
end

T["prompt handlers replace session handlers for that event only"] = function()
  local session_log, session_on = recorder({ "text", "done" })
  local _, session = make({ replies = { { text("a"), DONE }, { text("b"), DONE } } }, { on = session_on })
  local prompt_log, prompt_on = recorder({ "text" })

  session:prompt({ content = "one", on = prompt_on }):wait(1000)
  eq(kinds(prompt_log), { "text" })
  eq(kinds(session_log), { "done" })

  session:prompt({ content = "two" }):wait(1000)
  eq(kinds(session_log), { "done", "text", "done" })
  eq(#prompt_log, 1)
end

T["prompting during a reply raises"] = function()
  local _, session = make({ replies = { { text("a"), DONE } } })
  local task = session:prompt({ content = "one" })
  MiniTest.expect.error(function()
    session:prompt({ content = "two" })
  end, "a reply is already in progress")
  task:wait(1000)
end

T["prompting after close raises"] = function()
  local _, session = make({ replies = { { text("a"), DONE } } })
  session:close()
  session:close()
  MiniTest.expect.error(function()
    session:prompt({ content = "one" })
  end, "closed")
end

T["a prompt without content raises an error"] = function()
  local session = sdk.session({ adapter = require("agentsdk.test").adapter({}) })
  for _, opts in ipairs({ "hi", {} }) do
    local ok, err = pcall(session.prompt, session, opts)
    eq({ ok, err:find("a prompt needs content", 1, true) ~= nil }, { false, true })
  end
end

T["a done handler can prompt again"] = function()
  local _, session = make({ replies = { { text("a"), DONE }, { text("b"), DONE } } })
  local second
  local first = session:prompt({
    content = "one",
    on = {
      done = function()
        second = session:prompt({ content = "two" })
      end,
    },
  })
  first:wait(1000)
  eq((second:wait(1000)).text, "b")
end

T["closing the task mid-stream cancels exactly once"] = function()
  local scripted, session = make({ replies = { many_texts() } })
  local log, on = recorder({ "text", "done", "error" })
  local task
  on.text = function(event)
    log[#log + 1] = { "text", event }
    task:close()
  end
  task = session:prompt({ content = "hi", on = on })
  local ok, err = task:pwait(1000)
  vim.wait(50)

  eq(ok, false)
  eq(err, "closed")
  eq(kinds(log), { "text", "error" })
  eq(log[2][2].cancelled, true)
  eq(session.messages, {})
  eq(#scripted.requests, 1)
  session:prompt({ content = "again" }):close()
end

T["closing the task before the request starts sends nothing"] = function()
  local scripted, session = make({ replies = { many_texts() } })
  local log, on = recorder({ "text", "error" })
  local task = session:prompt({ content = "hi", on = on })
  task:close()
  vim.wait(50)
  eq(kinds(log), { "error" })
  eq(#scripted.requests, 0)
  eq(task:pwait(1000), false)
end

T["session:close mid-stream cancels exactly once"] = function()
  local _, session = make({ replies = { many_texts() } })
  local log, on = recorder({ "text", "done", "error" })
  on.text = function(event)
    log[#log + 1] = { "text", event }
    session:close()
  end
  local reply, err = session:prompt({ content = "hi", on = on }):wait(1000)
  vim.wait(50)

  eq(kinds(log), { "text", "error" })
  eq(log[2][2].cancelled, true)
  eq(reply, nil)
  eq(err.cancelled, true)
  eq(session.messages, {})
end

T["a throwing handler does not stop the turn"] = function()
  local _, session = make({ replies = { { text("a"), DONE } } })
  local surfaced = {}
  local schedule = vim.schedule
  vim.schedule = function(fn)
    schedule(function()
      local ok, err = pcall(fn)
      if not ok then
        surfaced[#surfaced + 1] = err
      end
    end)
  end

  local ok, reply = pcall(function()
    return session
      :prompt({
        content = "hi",
        on = {
          text = function()
            error("boom", 0)
          end,
        },
      })
      :wait(1000)
  end)
  vim.wait(50)
  vim.schedule = schedule

  eq(ok, true)
  eq(reply.text, "a")
  eq(surfaced, { "boom" })
end

T["history alternates and the second request holds the first exchange"] = function()
  local scripted, session = make({ replies = { { text("one"), DONE }, { text("two"), DONE } } })
  session:prompt({ content = "first" }):wait(1000)
  session:prompt({ content = "second" }):wait(1000)

  eq(
    vim.tbl_map(function(m)
      return m.role
    end, session.messages),
    { "user", "llm", "user", "llm" }
  )
  eq(session.messages[1].content, "first")
  eq(session.messages[4].content, "two")
  eq(scripted.requests[2].messages, {
    { role = "user", content = "first" },
    { role = "llm", content = "one" },
    { role = "user", content = "second" },
  })
end

local function read_file_call(id)
  return { type = "tool_call", id = id, name = "read_file", arguments = { path = id .. ".lua" } }
end

local function answering(log)
  return {
    text = function(event)
      log[#log + 1] = "text:" .. event.text
    end,
    request = {
      tool_call = function(call)
        log[#log + 1] = "tool_call:" .. call.id
        call.respond("contents of " .. call.arguments.path)
      end,
    },
    done = function(reply)
      log[#log + 1] = "done:" .. reply.text
    end,
  }
end

T["answering a tool call sends a tool update on http"] = function()
  local _, session = make({ replies = { { read_file_call("a"), read_file_call("b"), DONE }, { text("ok"), DONE } } })
  local updates = {}
  session
    :prompt({
      content = "go",
      on = {
        tool_update = function(update)
          updates[#updates + 1] = { update.id, update.status, update.output }
        end,
        request = {
          tool_call = function(call)
            if call.id == "a" then
              call.respond("fine")
            else
              call.fail("no such file")
            end
          end,
        },
      },
    })
    :wait(1000)
  eq(updates, { { "a", "completed", "fine" }, { "b", "failed", "no such file" } })
end

T["a tool call is answered and the same prompt carries on to one done"] = function()
  local scripted, session = make({
    replies = {
      { { type = "reasoning", text = "r" }, text("Reading. "), read_file_call("a"), DONE },
      { text("It moved."), DONE },
    },
  })
  local log = {}
  local reply = session:prompt({ content = "why?", on = answering(log) }):wait(1000)

  eq(log, { "text:Reading. ", "tool_call:a", "text:It moved.", "done:Reading. It moved." })
  eq(reply.tool_calls, {
    {
      id = "a",
      name = "read_file",
      arguments = { path = "a.lua" },
      status = "completed",
      output = "contents of a.lua",
    },
  })
  eq(#scripted.requests, 2)
  eq(session.messages, {
    { role = "user", content = "why?" },
    {
      role = "llm",
      content = "Reading. ",
      reasoning = { content = "r" },
      tools = {
        calls = {
          { id = "a", type = "function", ["function"] = { name = "read_file", arguments = '{"path":"a.lua"}' } },
        },
      },
    },
    { role = "tool", content = "contents of a.lua", tools = { call_id = "a" } },
    { role = "llm", content = "It moved." },
  })
  eq(scripted.requests[2].messages, vim.list_slice(session.messages, 1, 3))
end

T["a handler that changes a call's arguments leaves the history as the model sent it"] = function()
  for _, transport in ipairs({ "http", "acp" }) do
    local call = read_file_call("a")
    call.arguments.range = { first = 1 }
    local replies = transport == "http" and { { call, DONE }, { text("ok"), DONE } } or { { call, DONE } }
    local scripted, session = make({ type = transport, replies = replies })
    session
      :prompt({
        content = "go",
        on = {
          request = {
            tool_call = function(data)
              data.arguments.path = "/project/a.lua"
              data.arguments.range.first = 99
              data.respond("A")
            end,
          },
        },
      })
      :wait(1000)

    local sent = { path = "a.lua", range = { first = 1 } }
    eq(vim.json.decode(session.messages[2].tools.calls[1]["function"].arguments), sent)
    if transport == "http" then
      eq(vim.json.decode(scripted.requests[2].messages[2].tools.calls[1]["function"].arguments), sent)
    end
  end
end

T["nothing is sent until every tool call is answered, and results keep call order"] = function()
  local scripted, session = make({
    replies = { { read_file_call("a"), read_file_call("b"), DONE }, { text("ok"), DONE } },
  })
  local calls = {}
  local task = session:prompt({
    content = "go",
    on = {
      request = {
        tool_call = function(call)
          calls[call.id] = call
        end,
      },
    },
  })
  vim.wait(50)
  eq(#scripted.requests, 1)

  calls.b.respond("B")
  vim.wait(50)
  eq(#scripted.requests, 1)

  calls.a.respond("A")
  calls.a.respond("again")
  local reply = task:wait(1000)
  eq(reply.text, "ok")
  eq(session.messages[3], { role = "tool", content = "A", tools = { call_id = "a" } })
  eq(session.messages[4], { role = "tool", content = "B", tools = { call_id = "b" } })
end

T["a failed tool call is sent as an error result"] = function()
  local _, session = make({ replies = { { read_file_call("a"), DONE }, { text("ok"), DONE } } })
  session
    :prompt({
      content = "go",
      on = {
        request = {
          tool_call = function(call)
            call.fail("Could not read a.lua")
          end,
        },
      },
    })
    :wait(1000)
  eq(
    session.messages[3],
    { role = "tool", content = "Could not read a.lua", tools = { call_id = "a", is_error = true } }
  )
end

T["without a tool_call handler the session fails the call"] = function()
  local _, session = make({ replies = { { read_file_call("a"), DONE }, { text("ok"), DONE } } })
  local reply = session:prompt({ content = "go" }):wait(1000)
  eq(reply.text, "ok")
  eq(session.messages[3].tools.is_error, true)
end

T["stream = false with a tool call delivers each request's events in order"] = function()
  local _, session = make({
    replies = { { text("Reading. "), read_file_call("a"), DONE }, { text("It moved."), DONE } },
  })
  local log = {}
  session:prompt({ content = "why?", stream = false, on = answering(log) }):wait(1000)
  eq(log, { "text:Reading. ", "tool_call:a", "text:It moved.", "done:Reading. It moved." })
end

local function roles(messages)
  return vim.tbl_map(function(m)
    return m.role
  end, messages)
end

T["an error after a finished tool call keeps the call, and retry carries on from it"] = function()
  local scripted, session = make({
    replies = {
      { read_file_call("a"), DONE },
      { text("half an ans"), { type = "error", message = "overloaded" } },
      { text("ok"), DONE },
    },
  })
  local _, err = session:prompt({ content = "go", on = answering({}) }):wait(1000)
  eq(err.prompt, "go")
  eq(roles(session.messages), { "user", "llm", "tool" })
  eq(session.messages[3].content, "contents of a.lua")

  local reply = session:prompt({ content = err.retry }):wait(1000)
  eq(reply.text, "ok")
  eq(roles(scripted.requests[3].messages), { "user", "llm", "tool", "user" })
  eq(scripted.requests[3].messages[4].content ~= "go", true)
end

T["stopping with some tool calls answered pairs the rest with an error"] = function()
  local _, session = make({ replies = { { read_file_call("a"), read_file_call("b"), DONE } } })
  local task = session:prompt({
    content = "go",
    on = {
      request = {
        tool_call = function(call)
          if call.id == "a" then
            call.respond("A")
          end
        end,
      },
    },
  })
  vim.wait(50)
  task:close()
  task:pwait(1000)
  vim.wait(50)

  eq(roles(session.messages), { "user", "llm", "tool", "tool" })
  eq(session.messages[3], { role = "tool", content = "A", tools = { call_id = "a" } })
  eq(session.messages[4].tools, { call_id = "b", is_error = true })
end

---Stop a prompt over HTTP from its second tool call, with the first answered
---@param stop fun(session: table, task: table)
local function stop_in_second_handler(stop)
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  fake.on_call = function(call)
    local calls = {}
    for index, id in ipairs({ "a", "b" }) do
      calls[index] = {
        id = id,
        type = "function",
        ["function"] = { name = "read_file", arguments = ('{"path":"%s.lua"}'):format(id) },
      }
    end
    local message = { role = "assistant", content = "Reading. ", tool_calls = calls }
    fake_http.deliver(call, vim.json.encode({ choices = { { index = 0, message = message } } }))
  end

  agentsdk.setup({ adapters = { openai = { base = "openai", env = { api_key = "cmd:printf dummy-key" } } } })
  local session = sdk.session({ adapter = sdk.adapter("openai") })
  local task, err
  task = session:prompt({
    content = "go",
    on = {
      error = function(data)
        err = data
      end,
      request = {
        tool_call = function(call)
          if call.id == "a" then
            return call.respond("A")
          end
          stop(session, task)
        end,
      },
    },
  })
  vim.wait(1000, function()
    return err ~= nil
  end)
  eq(#fake.calls, 1)
  return session, err
end

local STOPS = {
  ["closing the task"] = function(_, task)
    task:close()
  end,
  ["closing the session"] = function(session)
    session:close()
  end,
}

for name, stop in pairs(STOPS) do
  T[name .. " from a tool_call handler over HTTP keeps a call already answered"] = function()
    local session, err = stop_in_second_handler(stop)
    eq(err.cancelled, true)
    eq(roles(session.messages), { "user", "llm", "tool", "tool" })
    eq(session.messages[2].content, "")
    eq(session.messages[3], { role = "tool", content = "A", tools = { call_id = "a" } })
    eq(session.messages[4].tools, { call_id = "b", is_error = true })
    eq(err.retry ~= "go", true)
  end
end

T["on acp, a failed prompt records a finished tool call and retry doesn't repeat the prompt"] = function()
  for status, kept in pairs({ completed = true, in_progress = false }) do
    local _, session = make({
      type = "acp",
      replies = {
        {
          { type = "tool_call", id = "t", kind = "edit", status = "pending" },
          { type = "tool_update", id = "t", status = status },
          { type = "error", message = "bad" },
        },
      },
    })
    local _, err = session:prompt({ content = "go" }):wait(1000)
    eq(roles(session.messages), kept and { "user", "llm" } or {})
    eq(err.retry == "go", not kept)
  end
end

T["stopping while a tool call is unanswered sends nothing more"] = function()
  local scripted, session = make({ replies = { { read_file_call("a"), DONE }, { text("ok"), DONE } } })
  local pending, stopped
  local task = session:prompt({
    content = "go",
    on = {
      request = {
        tool_call = function(call)
          pending = call
        end,
      },
      error = function(event)
        stopped = event
      end,
    },
  })
  vim.wait(50)
  task:close()
  task:pwait(1000)
  vim.wait(50)
  pending.respond("late")
  vim.wait(50)

  eq(stopped.cancelled, true)
  eq(#scripted.requests, 1)
  eq(session.messages, {})
end

T["on acp, respond and fail do nothing"] = function()
  local scripted, session =
    make({ type = "acp", replies = { { { type = "tool_call", id = "t", kind = "read" }, text("ok"), DONE } } })
  local reply = session
    :prompt({
      content = "go",
      on = {
        request = {
          tool_call = function(call)
            call.respond("ignored")
            call.fail("ignored")
          end,
        },
      },
    })
    :wait(1000)
  eq(reply.text, "ok")
  eq(#scripted.requests, 1)
  eq(#session.messages, 2)
end

T["set_messages replaces the history on http"] = function()
  local scripted, session = make({ replies = { { text("a"), DONE } } })
  local history = { { role = "user", content = "old" }, { role = "llm", content = "older" } }
  session:set_messages(history)
  history[1].content = "changed"
  eq(session.messages[1].content, "old")

  session:prompt({ content = "new" }):wait(1000)
  eq(scripted.requests[1].messages[1].content, "old")
end

T["set_messages on acp changes nothing and says why"] = function()
  local _, session = make({ type = "acp", replies = { { text("a"), DONE }, { text("b"), DONE } } })
  session:prompt({ content = "one" }):wait(1000)
  local before = vim.deepcopy(session.messages)

  local ok, err = session:set_messages({})
  eq(ok, false)
  eq(err:find("ACP agent owns its history", 1, true) ~= nil, true)
  eq(session.messages, before)

  local reply = session:prompt({ content = "two" }):wait(1000)
  eq(reply.text, "b")
end

T["set_messages raises during a reply"] = function()
  local _, http = make({ replies = { { text("a"), DONE } } })
  local task = http:prompt({ content = "hi" })
  MiniTest.expect.error(function()
    http:set_messages({})
  end, "in progress")
  task:wait(1000)
end

T["acp sessions record the conversation but send no messages"] = function()
  local scripted, session = make({
    type = "acp",
    replies = {
      { { type = "reasoning", text = "hm" }, { type = "tool_call", id = "t", kind = "read" }, text("a"), DONE },
      { text("b"), DONE },
    },
  })
  session:prompt({ content = "one" }):wait(1000)
  session:prompt({ content = "two" }):wait(1000)

  eq(#session.messages, 4)
  eq(session.messages[1], { role = "user", content = "one" })
  eq(session.messages[2].content, "a")
  eq(session.messages[2].reasoning, { content = "hm" })
  eq(session.messages[2].tools.calls[1].id, "t")
  eq(session.messages[4], { role = "llm", content = "b" })
  eq(scripted.requests[2].messages, nil)
end

local ALLOW_AND_REJECT = {
  { id = "allow", name = "Allow", kind = "allow_once" },
  { id = "reject_always", name = "Never", kind = "reject_always" },
  { id = "reject", name = "Reject", kind = "reject_once" },
}

local function permission(options)
  return {
    type = "permission_request",
    tool_call = { id = "t", kind = "execute" },
    options = options,
  }
end

T["a prompt's request handler replaces the session's for that request only"] = function()
  local _, session = make({
    type = "acp",
    replies = { { permission(ALLOW_AND_REJECT), { type = "tool_call", id = "t" }, DONE } },
  }, {
    on = {
      request = {
        permission = function(request)
          request.respond("allow")
        end,
        tool_call = function()
          error("the prompt's handler should have run")
        end,
      },
    },
  })
  local seen
  session
    :prompt({
      content = "go",
      on = {
        request = {
          tool_call = function(call)
            seen = call.id
          end,
        },
      },
    })
    :wait(1000)
  eq(seen, "t")
end

T["a permission handler's response is recorded and the reply continues"] = function()
  local scripted, session = make({
    type = "acp",
    replies = { { text("before"), permission(ALLOW_AND_REJECT), text("after"), DONE } },
  })
  local seen
  local reply = session
    :prompt({
      content = "hi",
      on = {
        request = {
          permission = function(request)
            seen = request
            request.respond("allow")
          end,
        },
      },
    })
    :wait(1000)

  eq(scripted.responses, { "allow" })
  eq(seen.tool_call.kind, "execute")
  eq(seen.options[1].id, "allow")
  eq(reply.text, "beforeafter")
end

T["without a handler the session rejects with the reject_once option"] = function()
  local scripted, session = make({ type = "acp", replies = { { permission(ALLOW_AND_REJECT), DONE } } })
  session:prompt({ content = "hi" }):wait(1000)
  eq(scripted.responses, { "reject" })
end

T["without a handler the session falls back to reject_always"] = function()
  local scripted, session = make({
    type = "acp",
    replies = {
      { permission({ { id = "allow", kind = "allow_once" }, { id = "never", kind = "reject_always" } }), DONE },
    },
  })
  session:prompt({ content = "hi" }):wait(1000)
  eq(scripted.responses, { "never" })
end

T["without a reject option the session responds nil"] = function()
  local scripted, session = make({
    type = "acp",
    replies = { { permission({ { id = "allow", kind = "allow_once" } }), DONE } },
  })
  session:prompt({ content = "hi" }):wait(1000)
  eq(scripted.responses, { vim.NIL })
end

T["respond twice records once"] = function()
  local scripted, session = make({ type = "acp", replies = { { permission(ALLOW_AND_REJECT), DONE } } })
  session
    :prompt({
      content = "hi",
      on = {
        request = {
          permission = function(request)
            request.respond("allow")
            request.respond("reject")
          end,
        },
      },
    })
    :wait(1000)
  eq(scripted.responses, { "allow" })
end

T["permission requests are not held when stream = false"] = function()
  local scripted, session = make({ type = "acp", replies = { { text("a"), permission(ALLOW_AND_REJECT), DONE } } })
  local order = {}
  session
    :prompt({
      content = "hi",
      stream = false,
      on = {
        text = function()
          order[#order + 1] = "text"
        end,
        request = {
          permission = function(request)
            order[#order + 1] = "permission"
            request.respond("allow")
          end,
        },
      },
    })
    :wait(1000)
  eq(order, { "permission", "text" })
  eq(scripted.responses, { "allow" })
end

T["respond does nothing once the turn has finished"] = function()
  local scripted, session = make({ type = "acp", replies = { { permission(ALLOW_AND_REJECT), DONE } } })
  local late
  session:prompt({
    content = "hi",
    on = {
      request = {
        permission = function(request)
          late = request.respond
        end,
      },
    },
  })
  vim.wait(30)
  session:close()
  late("allow")
  eq(scripted.responses, {})
end

T["ask returns reply and fires session handlers"] = function()
  local log, on = recorder({ "text" })
  local _, session = make({ replies = { { text("a"), text("b"), DONE } } }, { on = on })
  local task = vim.async.run(function()
    return session:ask({ content = "hi" })
  end)
  local reply, err = task:wait(1000)
  eq(reply.text, "ab")
  eq(err, nil)
  eq(#log, 2)
end

T["ask returns nil and the error on error"] = function()
  local _, session = make({ replies = { { { type = "error", message = "bad" } } } })
  local task = vim.async.run(function()
    return session:ask({ content = "hi" })
  end)
  local reply, err = task:wait(1000)
  eq(reply, nil)
  eq(err.message, "bad")
end

T["closing the outer task stops the reply"] = function()
  local log, on = recorder({ "error" })
  local outer
  on.text = function()
    outer:close()
  end
  local scripted, session = make({ replies = { many_texts(), { text("next"), DONE } } }, { on = on })
  outer = vim.async.run(function()
    return session:ask({ content = "hi" })
  end)
  local ok, err = outer:pwait(1000)
  vim.wait(50)

  eq(ok, false)
  eq(err, "closed")
  eq(#log, 1)
  eq(log[1][2].cancelled, true)
  eq(#scripted.requests, 1)

  on.text = nil
  eq(session:prompt({ content = "again" }):wait(1000).text, "next")
end

T["handlers run off the fast context"] = function()
  local in_fast = {}
  local adapter = {
    type = "http",
    connect = function()
      return {
        request = function(_, opts)
          local timer = vim.uv.new_timer()
          timer:start(1, 0, function()
            timer:close()
            opts.emit({ type = "text", text = "a" })
            opts.emit({ type = "text", text = "b" })
            opts.emit({ type = "done" })
          end)
        end,
        close = function() end,
      }
    end,
  }
  agentsdk.setup({ adapters = { fast = adapter } })
  local session = sdk.session({ adapter = sdk.adapter("fast") })
  local seen = {}
  local reply = session
    :prompt({
      content = "hi",
      on = {
        text = function(event)
          in_fast[#in_fast + 1] = vim.in_fast_event()
          seen[#seen + 1] = event.text
        end,
        done = function()
          in_fast[#in_fast + 1] = vim.in_fast_event()
        end,
      },
    })
    :wait(1000)

  eq(in_fast, { false, false, false })
  eq(seen, { "a", "b" })
  eq(reply.text, "ab")
end

T["a failing connect becomes an error event"] = function()
  agentsdk.setup({
    adapters = {
      broken = {
        type = "http",
        connect = function()
          error("no network", 0)
        end,
      },
    },
  })
  local session = sdk.session({ adapter = sdk.adapter("broken") })
  local reply, err = session:prompt({ content = "hi" }):wait(1000)
  eq(reply, nil)
  eq(err.message, "no network")

  -- The failed turn is over, so the session takes the next prompt
  local _, again = session:prompt({ content = "again" }):wait(1000)
  eq(again.message, "no network")
end

T["a failing request becomes an error event"] = function()
  agentsdk.setup({
    adapters = {
      broken = {
        type = "http",
        connect = function()
          return {
            request = function()
              error("refused", 0)
            end,
            close = function() end,
          }
        end,
      },
    },
  })
  local session = sdk.session({ adapter = sdk.adapter("broken") })
  local _, err = session:prompt({ content = "hi" }):wait(1000)
  eq(err.message, "refused")
end

T["connects once and closes the connection on session close"] = function()
  local connects, closes = 0, 0
  agentsdk.setup({
    adapters = {
      counting = {
        type = "http",
        connect = function()
          connects = connects + 1
          return {
            request = function(_, opts)
              vim.schedule(function()
                opts.emit({ type = "done" })
              end)
            end,
            close = function()
              closes = closes + 1
            end,
          }
        end,
      },
    },
  })
  local session = sdk.session({ adapter = sdk.adapter("counting") })
  session:prompt({ content = "a" }):wait(1000)
  session:prompt({ content = "b" }):wait(1000)
  session:close()
  eq({ connects, closes }, { 1, 1 })
end

T["VimLeavePre closes every connected session"] = function()
  local closes = 0
  agentsdk.setup({
    adapters = {
      counting = {
        type = "http",
        connect = function()
          return {
            request = function(_, opts)
              vim.schedule(function()
                opts.emit({ type = "done" })
              end)
            end,
            close = function()
              closes = closes + 1
            end,
          }
        end,
      },
    },
  })
  local first = sdk.session({ adapter = sdk.adapter("counting") })
  local second = sdk.session({ adapter = sdk.adapter("counting") })
  first:prompt({ content = "a" }):wait(1000)
  second:prompt({ content = "a" }):wait(1000)

  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "agentsdk" })
  eq(closes, 2)
  eq(first.closed and second.closed, true)
end

T["the effective model is the session's or the adapter's"] = function()
  local scripted, session = make({ model = "default", replies = { { DONE }, { DONE } } })
  session:prompt({ content = "a" }):wait(1000)
  eq(scripted.requests[1].model, "default")

  scripted = test.adapter({ model = "default", replies = { { DONE } } })
  agentsdk.setup({ adapters = { scripted = scripted } })
  sdk.session({ adapter = sdk.adapter("scripted"), model = "override" }):prompt({ content = "a" }):wait(1000)
  eq(scripted.requests[1].model, "override")
end

T["the session's mode and thought_level reach the adapter"] = function()
  local scripted = test.adapter({ replies = { { DONE } } })
  agentsdk.setup({ adapters = { scripted = scripted } })
  sdk
    .session({ adapter = sdk.adapter("scripted"), mode = "plan", thought_level = "high" })
    :prompt({ content = "a" })
    :wait(1000)
  eq(scripted.requests[1].thought_level, "high")
  eq(scripted.requests[1].mode, "plan")
end

local TOOLS = { { name = "read_file", description = "Read a file", parameters = { type = "object" } } }

T["the session's tools reach every request of a prompt"] = function()
  local scripted = test.adapter({
    replies = {
      { { type = "tool_call", id = "a", name = "read_file", arguments = {} }, DONE },
      { DONE },
    },
  })
  agentsdk.setup({ adapters = { scripted = scripted } })
  local session = sdk.session({
    adapter = sdk.adapter("scripted"),
    tools = TOOLS,
    on = {
      request = {
        tool_call = function(data)
          data.respond("x")
        end,
      },
    },
  })
  session:prompt({ content = "a" }):wait(1000)
  eq(#scripted.requests, 2)
  eq(scripted.requests[1].tools, TOOLS)
  eq(scripted.requests[2].tools, TOOLS)
end

T["changing the plugin's tool table after the session starts changes nothing"] = function()
  local tools = vim.deepcopy(TOOLS)
  local scripted = test.adapter({ replies = { { DONE } } })
  agentsdk.setup({ adapters = { scripted = scripted } })
  local session = sdk.session({ adapter = sdk.adapter("scripted"), tools = tools })
  tools[1].name = "changed"
  session:prompt({ content = "a" }):wait(1000)
  eq(scripted.requests[1].tools[1].name, "read_file")
end

T["invalid tools raise when the session is created"] = function()
  agentsdk.setup({ adapters = { scripted = test.adapter() } })
  MiniTest.expect.error(function()
    sdk.session({ adapter = sdk.adapter("scripted"), tools = { { name = "read file", description = "d" } } })
  end, "tool 1 needs a name")
end

T["connect"] = MiniTest.new_set()

---Start a session on a complete adapter whose connection opens with `open`
local function opening(open)
  local count = { closes = 0, connects = 0 }
  agentsdk.setup({
    adapters = {
      custom = {
        type = "http",
        connect = function()
          count.connects = count.connects + 1
          return {
            close = function()
              count.closes = count.closes + 1
            end,
            open = open,
            request = function(_, opts)
              vim.schedule(function()
                opts.emit({ type = "done" })
              end)
            end,
          }
        end,
      },
    },
  })
  return sdk.session({ adapter = sdk.adapter("custom") }), count
end

T["connect"]["runs no handlers, fires no User events and adds no history"] = function()
  local log, on = recorder(ALL)
  local events = {}
  local id = vim.api.nvim_create_autocmd("User", {
    pattern = "AgentSDK*",
    callback = function(args)
      events[#events + 1] = args.match
    end,
  })
  MiniTest.finally(function()
    vim.api.nvim_del_autocmd(id)
  end)

  local scripted, session = make({ replies = { { DONE } } }, { on = on })
  eq(session:connect():wait(1000), true)
  local failing = opening(function()
    return nil, "no network"
  end)
  failing.on = on
  eq({ failing:connect():wait(1000) }, { nil, "no network" })
  vim.wait(20)
  eq({ log, events, session.messages, #scripted.requests }, { {}, {}, {}, 0 })
end

T["connect"]["a connection without open() is connected once it's created"] = function()
  local session, count = opening(nil)
  eq(session:connect():wait(1000), true)
  session:prompt({ content = "hi" }):wait(1000)
  eq(count.connects, 1)
end

T["connect"]["an error raised while connecting is returned, and the next prompt connects again"] = function()
  local session, count = opening(function()
    error("no network", 0)
  end)
  local ok, err = session:connect():wait(1000)
  eq({ ok, err:find("no network", 1, true) ~= nil }, { nil, true })
  eq(count, { closes = 1, connects = 1 })

  local _, prompt_err = session:prompt({ content = "hi" }):wait(1000)
  eq({ prompt_err, count.connects }, { nil, 2 })
end

T["connect"]["a failure leaves a prompt that's using the connection alone"] = function()
  local fail
  local session, count = opening(function()
    return vim.async.await(function(callback)
      fail = callback
    end)
  end)
  local task = session:connect()
  local prompt = session:prompt({ content = "hi" })
  vim.wait(1000, function()
    return fail ~= nil
  end)
  fail(nil, "no network")
  local _, err = prompt:wait(1000)
  eq({ err, count.closes, (task:wait(1000)) }, { nil, 0, nil })
end

T["connect"]["an MCP server the user hasn't set up is an error"] = function()
  local _, session = make(nil, { mcp_servers = { "missing" } })
  local ok, err = session:connect():wait(1000)
  eq({ ok, err:find('no MCP server named "missing"', 1, true) ~= nil }, { nil, true })
end

T["connect"]["raises on a closed session"] = function()
  local _, session = make()
  session:close()
  MiniTest.expect.error(function()
    session:connect()
  end, "the session is closed")
end

T["connect"]["closing the session straight away connects nothing"] = function()
  local session, count = opening(nil)
  local task = session:connect()
  session:close()
  eq({ (task:wait(1000)), count.connects }, { nil, 0 })
  vim.wait(20)
  eq(count.connects, 0)
end

T["connect"]["a connecting or connected session can't resume, but one that failed can"] = function()
  local _, session = make()
  local function resume()
    session:resume({ id = "past" })
  end
  local task = session:connect()
  MiniTest.expect.error(resume, "already started")
  task:wait(1000)
  MiniTest.expect.error(resume, "already started")

  session = opening(function()
    return nil, "no network"
  end)
  session:connect():wait(1000)
  MiniTest.expect.no_error(resume)
end

T["options"] = MiniTest.new_set()

T["options"]["an adapter with its own connect has none, and none can be set"] = function()
  local heard = 0
  local _, session = make({ replies = { { DONE } } }, {
    on = {
      options = function()
        heard = heard + 1
      end,
    },
  })
  session:prompt({ content = "hi" }):wait(1000)
  local ok, err = session:set_option({ id = "model", value = "x" }):wait(1000)
  eq({ ok, err }, { false, "AgentSDK: the session has no model option" })
  eq({ session.options, session.model, heard }, { {}, nil, 0 })
end

T["options"]["set_option() raises without an id and a value"] = function()
  local _, session = make()
  MiniTest.expect.error(function()
    session:set_option({ id = "model" })
  end, "needs an id and a value")
end

T["options"]["a handler can close the session as it connects"] = function()
  agentsdk.setup({ adapters = { http = { base = "anthropic", env = { api_key = "cmd:printf key" } } } })
  for _, method in ipairs({ "connect", "prompt" }) do
    local session
    session = sdk.session({
      adapter = sdk.adapter("http"),
      on = {
        options = function()
          session:close()
        end,
      },
    })
    local result = session[method](session, { content = "hi" }):wait(1000)
    eq({ result, session.connection }, { nil, nil })
  end
end

T["title and context usage over HTTP"] = MiniTest.new_set()

local over_http = T["title and context usage over HTTP"]

local function usage(input, output)
  return { type = "usage", input_tokens = input, output_tokens = output }
end

---Start an HTTP session whose adapter knows how much its model holds
local function measured(replies, model)
  local scripted = test.adapter({ model = model or "big", replies = replies })
  scripted.models = { big = { meta = { context_window = 1000 } }, plain = {} }
  agentsdk.setup({ adapters = { scripted = scripted } })
  local log, on = recorder({ "available_commands", "title", "context_usage", "text", "usage", "done" })
  return sdk.session({ adapter = sdk.adapter("scripted"), on = on }), log
end

over_http["the title is the first line of the first prompt, and runs its handler once"] = function()
  local session, log = measured({ { text("a"), DONE }, { text("b"), DONE } })
  eq({ session.title, session.context_usage, session.available_commands }, { nil, nil, {} })

  session:prompt({ content = { { type = "text", text = "\n Fix the login bug\nIt fails" } } }):wait(1000)
  session:prompt({ content = "Thanks" }):wait(1000)
  eq(kinds(log), { "title", "text", "done", "text", "done" })
  eq({ log[1][2], session.title }, { { title = "Fix the login bug" }, "Fix the login bug" })
  eq(session.available_commands, {})
end

over_http["the title follows a prompt that replaces one the history dropped"] = function()
  local session = measured({ { { type = "error", message = "overloaded" } }, { text("a"), DONE } })
  session:prompt({ content = "one" }):wait(1000)
  eq(session.title, "one")
  session:prompt({ content = "two" }):wait(1000)
  eq(session.title, "two")
end

over_http["the title and context usage go when the history is emptied"] = function()
  local session, log = measured({ { usage(1, 1), DONE } })
  session:prompt({ content = "one" }):wait(1000)
  session:set_messages({})
  eq({ session.title, session.context_usage, log[#log] }, { nil, nil, { "title", {} } })

  session:set_messages({ { role = "user", content = "restored" } })
  eq(session.title, "restored")
end

over_http["context usage is the latest request's, while usage adds up"] = function()
  local call = { type = "tool_call", id = "t", name = "read", arguments = {} }
  local session, log = measured({ { usage(100, 20), call, DONE }, { usage(150, 30), usage(150, 30), DONE } })
  local reply = session
    :prompt({
      content = "hi",
      on = {
        request = {
          tool_call = function(data)
            data.respond("ok")
          end,
        },
      },
    })
    :wait(1000)

  local measures = vim.tbl_filter(function(entry)
    return entry[1] == "context_usage"
  end, log)
  eq(measures, {
    { "context_usage", { used = 120, context_window = 1000 } },
    { "context_usage", { used = 180, context_window = 1000 } },
  })
  eq(session.context_usage, { used = 180, context_window = 1000 })
  eq(reply.usage, { input_tokens = 250, output_tokens = 50 })
end

over_http["the context window is nil when the model's entry has none"] = function()
  for _, model in ipairs({ "plain", "unlisted" }) do
    local session = measured({ { usage(100, 20), DONE } }, model)
    session:prompt({ content = "hi" }):wait(1000)
    eq(session.context_usage, { used = 120 })
  end
end

over_http["neither handler waits for a reply that isn't streamed"] = function()
  local session, log = measured({ { text("a"), usage(1, 1), DONE } })
  session:prompt({ content = "hi", stream = false }):wait(1000)
  eq(kinds(log), { "title", "context_usage", "text", "usage", "done" })
end

T["an adapter can say something about its session with no reply in progress"] = function()
  local emit
  local adapter = {
    type = "acp",
    connect = function(opts)
      emit = opts.emit
      return { close = function() end, request = function() end }
    end,
  }
  agentsdk.setup({ adapters = { custom = adapter } })
  local log, on = recorder({ "title", "text" })
  local session = sdk.session({ adapter = sdk.adapter("custom"), on = on })
  session:connect():wait(1000)
  emit({ type = "title", title = "Named" })
  emit({ type = "text", text = "no reply to add this to" })
  eq(log, { { "title", { title = "Named" } } })
end

over_http["the context window follows the model when it's switched"] = function()
  local fake = fake_http.install()
  MiniTest.finally(fake.restore)
  fake.on_call = function(call)
    fake_http.deliver(call, fake_http.read("tests/stubs/openai_streaming.txt"))
  end
  agentsdk.setup({
    adapters = {
      http = {
        base = "openai",
        env = { api_key = "cmd:printf key" },
        models = { big = { meta = { context_window = 1000 } }, small = { meta = { context_window = 500 } } },
      },
    },
  })
  local log, on = recorder({ "context_usage" })
  local session = sdk.session({ adapter = sdk.adapter("http"), model = "big", on = on })
  session:connect():wait(1000)
  session:set_option({ id = "model", value = "small" }):wait(1000)
  eq({ log, session.context_usage }, { {}, nil })

  session:prompt({ content = "hi" }):wait(1000)
  session:set_option({ id = "model", value = "big" }):wait(1000)
  eq(log, {
    { "context_usage", { used = 412, context_window = 500 } },
    { "context_usage", { used = 412, context_window = 1000 } },
  })
  eq(session.context_usage, { used = 412, context_window = 1000 })
end

return T
