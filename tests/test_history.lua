local history = require("agentsdk.history")

local eq = MiniTest.expect.equality

local DONE = { type = "done" }

local function tool_call(id)
  return { type = "tool_call", id = id, name = "read_file", arguments = { path = id } }
end

---The `llm` message for a request that brought back these tool calls
local function llm_message(ids, content)
  local calls = {}
  for index, id in ipairs(ids) do
    calls[index] = {
      id = id,
      type = "function",
      ["function"] = { name = "read_file", arguments = ('{"path":"%s"}'):format(id) },
    }
  end
  return { role = "llm", content = content or "", tools = { calls = calls } }
end

local function tool_message(id, content, is_error)
  return { role = "tool", content = content, tools = { call_id = id, is_error = is_error } }
end

local GO = { role = "user", content = "go" }

local function new_prompt(transport)
  return history.new_prompt({ prompt = "go", transport = transport })
end

---Add tool calls to a prompt, and return each one's index by its id
local function add_tool_calls(addition, ids)
  local indexes = {}
  for _, id in ipairs(ids) do
    indexes[id] = addition:add_tool_call(tool_call(id)).index
  end
  return indexes
end

local T = MiniTest.new_set()

T["reply"] = MiniTest.new_set()

T["reply"]["gathers the text, reasoning, usage and tool calls"] = function()
  local addition = new_prompt("acp")
  addition:add_reasoning({ type = "reasoning", text = "think " })
  addition:add_reasoning({ type = "reasoning", text = "more" })
  addition:add_usage({ type = "usage", input = 1, output = 2 })
  addition:add_usage({ type = "usage", output = 5 })
  addition:add_tool_call({ type = "tool_call", id = "t1", title = "Read", kind = "read" })
  addition:add_text({ type = "text", text = "a" })
  addition:add_text({ type = "text", text = "b" })
  eq(addition:end_reply_part(DONE), true)
  eq(addition:build_reply(), {
    reasoning = "think more",
    text = "ab",
    tool_calls = { { id = "t1", title = "Read", kind = "read" } },
    usage = { input = 1, output = 5 },
  })
end

T["reply"]["has no reasoning or usage when none came"] = function()
  local addition = new_prompt("http")
  addition:add_text({ type = "text", text = "x" })
  eq(addition:end_reply_part(DONE), true)
  eq(addition:build_reply(), { text = "x", tool_calls = {} })
  eq(addition.messages, { GO, { role = "llm", content = "x" } })
end

T["reply"]["the adapter's own reasoning is kept in the history, but not in the reply"] = function()
  local formed = { content = "r", _data = { signature = "sig" } }
  local addition = new_prompt("http")
  addition:add_reasoning({ type = "reasoning", text = "r" })
  addition:add_text({ type = "text", text = "hi" })
  addition:end_reply_part({ type = "done", reasoning = formed })
  eq(addition.messages[2], { role = "llm", content = "hi", reasoning = formed })
  eq(addition:build_reply().reasoning, "r")
end

T["reply"]["a call's opaque data is kept in the history alone"] = function()
  local addition = new_prompt("http")
  local event = vim.tbl_extend("force", tool_call("a"), { _data = { signature = "sig" } })
  local added = addition:add_tool_call(event)
  addition:end_reply_part(DONE)
  eq(added.tool_call, { id = "a", name = "read_file", arguments = { path = "a" } })
  eq(addition:build_reply().tool_calls, { added.tool_call })
  eq(addition.messages[2].tools.calls[1]._data, { signature = "sig" })
  eq(event._data, { signature = "sig" })
end

T["reply"]["changing the returned call changes neither the history nor the reply"] = function()
  local addition = new_prompt("http")
  local added = addition:add_tool_call(tool_call("a"))
  added.tool_call.arguments.path = "changed"
  addition:end_reply_part(DONE)
  eq(addition.messages[2], llm_message({ "a" }))
  eq(addition:build_reply().tool_calls[1].arguments, { path = "a" })
end

T["reply"]["an update changes only the call it names"] = function()
  local addition = new_prompt("acp")
  add_tool_calls(addition, { "a", "b" })
  addition:update_tool_call({ type = "tool_update", id = "b", status = "completed", output = "B" })
  eq(addition:build_reply().tool_calls, {
    { id = "a", name = "read_file", arguments = { path = "a" } },
    { id = "b", name = "read_file", arguments = { path = "b" }, status = "completed", output = "B" },
  })
end

T["usage is merged within an HTTP request and added up over several"] = function()
  local addition = new_prompt("http")
  eq(addition:count_tokens(), nil)
  addition:add_usage({ type = "usage", input_tokens = 10, output_tokens = 2, service_tier = "standard" })
  local indexes = add_tool_calls(addition, { "a" })
  addition:end_reply_part(DONE)
  addition:add_result({ content = "A", index = indexes.a })
  addition:take_results()

  addition:add_usage({ type = "usage", input_tokens = 30, output_tokens = 1, service_tier = "priority" })
  addition:add_usage({ type = "usage", output_tokens = 5 })
  eq(addition:count_tokens(), 35)
  addition:end_reply_part(DONE)
  eq(addition:build_reply().usage, { input_tokens = 40, output_tokens = 7, service_tier = "priority" })
end

T["tool results"] = MiniTest.new_set()

T["tool results"]["wait for every call, and keep the order the calls came in"] = function()
  local addition = new_prompt("http")
  local indexes = add_tool_calls(addition, { "a", "b", "c" })
  eq(addition:end_reply_part(DONE), false)

  addition:add_result({ content = "C", index = indexes.c })
  addition:add_result({ content = "no such file", index = indexes.b, is_error = true })
  eq(addition:take_results(), nil)
  addition:add_result({ content = "A", index = indexes.a })
  eq(addition:take_results(), {
    { type = "tool_result", tool_call_id = "a", content = "A" },
    { type = "tool_result", tool_call_id = "b", content = "no such file", is_error = true },
    { type = "tool_result", tool_call_id = "c", content = "C" },
  })
  eq(addition.messages, {
    GO,
    llm_message({ "a", "b", "c" }),
    tool_message("a", "A"),
    tool_message("b", "no such file", true),
    tool_message("c", "C"),
  })
  eq(addition:take_results(), nil)
end

T["tool results"]["wait for the reply to end when a call is answered before it does"] = function()
  local addition = new_prompt("http")
  local indexes = add_tool_calls(addition, { "a" })
  addition:add_result({ content = "A", index = indexes.a })
  eq(addition:take_results(), nil)
  eq(addition:end_reply_part(DONE), false)
  eq(#addition:take_results(), 1)
end

T["tool results"]["there are none to send after a reply with no tool calls"] = function()
  for _, transport in ipairs({ "http", "acp" }) do
    local addition = new_prompt(transport)
    addition:add_text({ type = "text", text = "x" })
    addition:end_reply_part(DONE)
    eq(addition:take_results(), nil)
  end
end

T["tool results"]["each answer updates the reply and returns the update for the plugin"] = function()
  for _, transport in ipairs({ "http", "acp" }) do
    local addition = new_prompt(transport)
    local indexes = add_tool_calls(addition, { "a", "b" })
    eq(
      addition:add_result({ content = "A", index = indexes.a }),
      { type = "tool_update", id = "a", status = "completed", output = "A" }
    )
    eq(
      addition:add_result({ content = "bad", index = indexes.b, is_error = true }),
      { type = "tool_update", id = "b", status = "failed", output = "bad" }
    )
    local calls = addition:build_reply().tool_calls
    eq({ calls[1].status, calls[1].output }, { "completed", "A" })
    eq({ calls[2].status, calls[2].output }, { "failed", "bad" })
  end
end

T["tool results"]["over ACP, none are added to the history"] = function()
  local addition = new_prompt("acp")
  local indexes = add_tool_calls(addition, { "a" })
  addition:add_result({ content = "A", index = indexes.a })
  eq(addition:end_reply_part(DONE), true)
  eq(addition.messages, { GO, llm_message({ "a" }) })
end

T["failed prompt over HTTP"] = MiniTest.new_set()

local over_http = T["failed prompt over HTTP"]

local NOTHING_KEPT = { messages = {}, retry = "go" }

over_http["with no reply at all, nothing is kept"] = function()
  eq(new_prompt("http"):fail(), NOTHING_KEPT)
end

over_http["with no calls answered, nothing is kept"] = function()
  local addition = new_prompt("http")
  add_tool_calls(addition, { "a", "b" })
  addition:end_reply_part(DONE)
  eq(addition:fail(), NOTHING_KEPT)
end

over_http["with some calls answered, the rest get an error result"] = function()
  local addition = new_prompt("http")
  local indexes = add_tool_calls(addition, { "a", "b", "c" })
  addition:end_reply_part(DONE)
  addition:add_result({ content = "B", index = indexes.b })
  eq(addition:fail(), {
    messages = {
      GO,
      llm_message({ "a", "b", "c" }),
      tool_message("a", history.UNANSWERED, true),
      tool_message("b", "B"),
      tool_message("c", history.UNANSWERED, true),
    },
    retry = history.CONTINUE,
  })
end

over_http["with every call answered but the results not taken, all are kept"] = function()
  local addition = new_prompt("http")
  local indexes = add_tool_calls(addition, { "a", "b" })
  addition:end_reply_part(DONE)
  addition:add_result({ content = "A", index = indexes.a })
  addition:add_result({ content = "B", index = indexes.b })
  eq(addition:fail(), {
    messages = { GO, llm_message({ "a", "b" }), tool_message("a", "A"), tool_message("b", "B") },
    retry = history.CONTINUE,
  })
end

---Start a prompt whose first HTTP request has finished and sent its results
local function after_finished_request()
  local addition = new_prompt("http")
  local indexes = add_tool_calls(addition, { "a" })
  addition:end_reply_part(DONE)
  addition:add_result({ content = "A", index = indexes.a })
  addition:take_results()
  return addition
end

local FIRST_REQUEST_KEPT = {
  messages = { GO, llm_message({ "a" }), tool_message("a", "A") },
  retry = history.CONTINUE,
}

over_http["an earlier finished request stays when nobody answered the next one's calls"] = function()
  local addition = after_finished_request()
  add_tool_calls(addition, { "b" })
  addition:end_reply_part(DONE)
  eq(addition:fail(), FIRST_REQUEST_KEPT)
end

over_http["an earlier finished request stays when the next reply is cut off"] = function()
  local addition = after_finished_request()
  addition:add_text({ type = "text", text = "half an ans" })
  eq(addition:fail(), FIRST_REQUEST_KEPT)
end

over_http["a reply cut off partway is dropped when no call was answered"] = function()
  local addition = new_prompt("http")
  addition:add_text({ type = "text", text = "half an ans" })
  add_tool_calls(addition, { "a" })
  eq(addition:fail(), NOTHING_KEPT)
end

over_http["a reply cut off partway keeps its calls once one is answered, without its text or reasoning"] = function()
  local addition = new_prompt("http")
  addition:add_reasoning({ type = "reasoning", text = "hm" })
  addition:add_text({ type = "text", text = "half an ans" })
  local indexes = add_tool_calls(addition, { "a", "b" })
  addition:add_result({ content = "A", index = indexes.a })
  eq(addition:fail(), {
    messages = {
      GO,
      llm_message({ "a", "b" }),
      tool_message("a", "A"),
      tool_message("b", history.UNANSWERED, true),
    },
    retry = history.CONTINUE,
  })
end

T["failed prompt over ACP"] = MiniTest.new_set()

T["failed prompt over ACP"]["keeps everything in one message when a tool call finished"] = function()
  for _, status in ipairs({ "completed", "failed" }) do
    local addition = new_prompt("acp")
    addition:add_reasoning({ type = "reasoning", text = "hm" })
    addition:add_text({ type = "text", text = "Reading. " })
    add_tool_calls(addition, { "a", "b" })
    addition:update_tool_call({ type = "tool_update", id = "a", status = status })
    addition:add_text({ type = "text", text = "half an ans" })

    local message = llm_message({ "a", "b" }, "Reading. half an ans")
    message.reasoning = { content = "hm" }
    eq(addition:fail(), { messages = { GO, message }, retry = history.CONTINUE })
  end
end

T["failed prompt over ACP"]["keeps nothing when no tool call finished"] = function()
  local addition = new_prompt("acp")
  addition:add_text({ type = "text", text = "half an ans" })
  add_tool_calls(addition, { "a" })
  addition:update_tool_call({ type = "tool_update", id = "a", status = "in_progress" })
  eq(addition:fail(), NOTHING_KEPT)
end

T["resume"] = MiniTest.new_set()

---Replay two prompts, the first with a tool call in its reply
local function replay()
  local addition = history.new_resume()
  addition:add_prompt({ type = "prompt", prompt = "Read a" })
  addition:add_reasoning({ type = "reasoning", text = "hm" })
  add_tool_calls(addition, { "a" })
  addition:add_text({ type = "text", text = "It's short" })
  addition:add_prompt({ type = "prompt", prompt = "Thanks" })
  addition:add_text({ type = "text", text = "See you" })
  return addition
end

local LAST_REPLY = { text = "See you", tool_calls = {} }

T["resume"]["rebuilds the conversation, and the reply holds only what followed the last prompt"] = function()
  local addition = replay()
  eq(addition:end_reply_part(DONE), true)
  local first_reply = llm_message({ "a" }, "It's short")
  first_reply.reasoning = { content = "hm" }
  eq(addition.messages, {
    { role = "user", content = "Read a" },
    first_reply,
    { role = "user", content = "Thanks" },
    { role = "llm", content = "See you" },
  })
  eq(addition:build_reply(), LAST_REPLY)
end

T["resume"]["saved messages replace the rebuilt conversation, but not the reply"] = function()
  local saved = { { role = "user", content = "Thanks" }, { role = "llm", content = "See you", _data = { id = 1 } } }
  local addition = replay()
  addition:end_reply_part({ type = "done", messages = saved })
  eq(addition.messages, saved)
  eq(addition:build_reply(), LAST_REPLY)
end

T["resume"]["a failure keeps nothing, even when a replayed tool call had finished"] = function()
  local addition = history.new_resume()
  addition:add_prompt({ type = "prompt", prompt = "Read a" })
  add_tool_calls(addition, { "a" })
  addition:update_tool_call({ type = "tool_update", id = "a", status = "completed" })
  eq(addition:fail(), { messages = {} })
end

T["resume"]["a prompt with no reply adds no empty message"] = function()
  local addition = history.new_resume()
  addition:add_prompt({ type = "prompt", prompt = "Thanks" })
  addition:add_prompt({ type = "prompt", prompt = "Hello?" })
  addition:end_reply_part(DONE)
  eq(addition.messages, { { role = "user", content = "Thanks" }, { role = "user", content = "Hello?" } })
  eq(addition:build_reply(), { text = "", tool_calls = {} })
end

return T
