local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local store = require("agentsdk.store")
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake, root, original_root, cwd

local function sse(...)
  local lines = {}
  for _, event in ipairs({ ... }) do
    lines[#lines + 1] = "data: " .. vim.json.encode(event)
  end
  return table.concat(lines, "\n\n") .. "\n\n"
end

local function start()
  return { type = "message_start", message = { usage = { input_tokens = 1, output_tokens = 1 } } }
end

local function stop(reason)
  return { type = "message_delta", delta = { stop_reason = reason }, usage = { output_tokens = 2 } }, {
    type = "message_stop",
  }
end

local TOOL_REPLY = sse(
  start(),
  { type = "content_block_start", index = 0, content_block = { type = "thinking", thinking = "" } },
  { type = "content_block_delta", index = 0, delta = { type = "thinking_delta", thinking = "hmm" } },
  { type = "content_block_delta", index = 0, delta = { type = "signature_delta", signature = "signed" } },
  { type = "content_block_stop", index = 0 },
  { type = "content_block_start", index = 1, content_block = { type = "tool_use", id = "t1", name = "read_file" } },
  { type = "content_block_delta", index = 1, delta = { type = "input_json_delta", partial_json = '{"path":"a.lua"}' } },
  { type = "content_block_stop", index = 1 },
  stop("tool_use")
)

local function text_reply(text)
  return sse(
    start(),
    { type = "content_block_start", index = 0, content_block = { type = "text", text = "" } },
    { type = "content_block_delta", index = 0, delta = { type = "text_delta", text = text } },
    { type = "content_block_stop", index = 0 },
    stop("end_turn")
  )
end

local TOOLS = {
  {
    name = "read_file",
    description = "Read a file",
    parameters = { type = "object", properties = { path = { type = "string" } } },
  },
}

local function adapter(name)
  local anthropic = { base = "anthropic", env = { api_key = "cmd:printf dummy-key" } }
  agentsdk.setup({ adapters = { claude = anthropic, other = anthropic } })
  return assert(sdk.adapter(name or "claude"))
end

local function make(opts)
  return sdk.session(vim.tbl_extend("force", {
    adapter = adapter(),
    save = true,
    tools = TOOLS,
    on = {
      request = {
        tool_call = function(data)
          data.respond("local M = {}")
        end,
      },
    },
  }, opts or {}))
end

local function answer(...)
  local replies = { ... }
  local first = #fake.calls
  fake.on_call = function(call, number)
    fake_http.deliver(call, replies[number - first])
  end
end

local function ask(session, content)
  local reply, err = session:prompt({ content = content }):wait(1000)
  eq(err, nil)
  return reply
end

local function list(name)
  store.flush()
  return vim.async
    .run(function()
      return sdk.past_sessions(adapter(name))
    end)
    :wait(1000)
end

local function files()
  return vim.fn.glob(root .. "/*/*", false, true)
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fake = fake_http.install()
      root, original_root, cwd = vim.fn.tempname(), store.root, vim.fn.getcwd()
      store.root = function()
        return root
      end
    end,
    post_case = function()
      fake.restore()
      store.flush()
      vim.fn.delete(root, "rf")
      store.root = original_root
      vim.fn.chdir(cwd)
    end,
  },
})

T["nothing is written unless the plugin asks"] = function()
  answer(text_reply("Hello"))
  ask(make({ save = false }), "Hi")
  eq(list(), {})
  eq(files(), {})
end

T["a saved session is listed by its first prompt, for its own adapter and directory only"] = function()
  answer(text_reply("Hello"))
  ask(make(), "Why does login fail?\nHere's the log")

  local past = list()
  eq({ #past, past[1].title }, { 1, "Why does login fail?" })
  eq(past[1].updated_at:match("^%d+%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$") ~= nil, true)
  eq(list("other"), {})
  vim.fn.chdir(vim.fn.fnamemodify(cwd, ":h"))
  eq(list(), {})
end

T["only the user can read a saved session"] = function()
  answer(text_reply("Hello"))
  ask(make(), "Hi")
  store.flush()
  local file = files()[1]
  eq(vim.fn.getfperm(file), "rw-------")
  eq(vim.fn.getfperm(vim.fs.dirname(file)), "rwx------")
end

T["the next prompt after a resume sends what it would have sent had the session never closed"] = function()
  answer(TOOL_REPLY, text_reply("An empty module"), text_reply("Bye"), text_reply("Bye"))
  local session = make()
  ask(session, "What's in a.lua?")
  local id = list()[1].id
  ask(session, "Thanks")
  local uninterrupted = fake.calls[#fake.calls].body.messages
  session:close()

  -- "Thanks" was saved too, so resume a copy from before it
  local before = vim.deepcopy(session.messages)
  before = vim.list_slice(before, 1, #before - 2)
  store.save({ adapter = "claude", cwd = cwd, id = id, messages = before })

  local resumed = make()
  resumed:resume({ id = id }):wait(1000)
  eq(resumed.messages, before)
  ask(resumed, "Thanks")
  eq(fake.calls[#fake.calls].body.messages, uninterrupted)
end

T["a resume replays the conversation, and never asks the plugin to run a tool again"] = function()
  answer(TOOL_REPLY, text_reply("An empty module"))
  ask(make(), "What's in a.lua?")

  local seen = {}
  local function on(kind, field)
    return function(data)
      seen[#seen + 1] = { kind, data[field] }
    end
  end
  local reply = make({
      on = {
        prompt = on("prompt", "prompt"),
        reasoning = on("reasoning", "text"),
        text = on("text", "text"),
        tool_update = on("tool_update", "output"),
        done = on("done", "text"),
        request = {
          tool_call = function(data)
            seen[#seen + 1] = { "tool_call", data.name, data.arguments, data.needs_result }
            data.respond("ran again")
          end,
        },
      },
    })
    :resume({ id = list()[1].id })
    :wait(1000)

  eq(seen, {
    { "prompt", "What's in a.lua?" },
    { "reasoning", "hmm" },
    { "tool_call", "read_file", { path = "a.lua" }, false },
    { "tool_update", "local M = {}" },
    { "text", "An empty module" },
    { "done", "An empty module" },
  })
  eq(reply.tool_calls[1].status, "completed")
end

T["a resumed session is saved over its old copy, or left alone without save"] = function()
  answer(text_reply("Hello"), text_reply("Two"), text_reply("Three"))
  ask(make(), "Hi")
  local id = list()[1].id

  local unsaved = make({ save = false })
  unsaved:resume({ id = id }):wait(1000)
  ask(unsaved, "Not kept")

  local saved = make()
  saved:resume({ id = id }):wait(1000)
  eq(#saved.messages, 2)
  ask(saved, "Kept")

  eq(#list(), 1)
  local again = make()
  again:resume({ id = id }):wait(1000)
  eq(#again.messages, 4)
end

T["emptying the history starts a new saved session and keeps the old one"] = function()
  answer(text_reply("Hello"), text_reply("Hello"))
  local session = make()
  ask(session, "First")
  session:set_messages({})
  ask(session, "Second")

  local titles = vim.tbl_map(function(item)
    return item.title
  end, list())
  table.sort(titles)
  eq(titles, { "First", "Second" })
end

T["a reply is on disk after Neovim exits straight after it"] = function()
  answer(text_reply("Hello"))
  ask(make(), "Hi")
  vim.api.nvim_exec_autocmds("VimLeavePre", { group = "agentsdk.store" })
  eq(
    vim.iter(files()):any(function(file)
      return file:match("%x+%.json$") ~= nil
    end),
    true
  )
end

T["exiting straight after a reply leaves one copy of the conversation"] = function()
  local script = vim.fn.tempname() .. ".lua"
  vim.fn.writefile(
    vim.split(
      ([[
        vim.opt.runtimepath:prepend(%q)
        local store = require("agentsdk.store")
        store.root = function() return %q end
        store.save({ adapter = "a", cwd = "/x", id = "ab", messages = { { role = "user", content = "Hi" } } })
        vim.cmd("qa!")
      ]]):format(cwd, root),
      "\n"
    ),
    script
  )
  vim.system({ vim.v.progpath, "--clean", "--headless", "-u", script }):wait(5000)
  local names = vim.tbl_map(vim.fs.basename, files())
  eq(names, { "ab.json" })
end

T["an id that isn't a saved session's never reaches a file outside the folder"] = function()
  local outside = vim.fs.joinpath(root, "outside.json")
  vim.fn.mkdir(root, "p")
  vim.fn.writefile({ "{}", '[{"role":"user","content":"secret"}]' }, outside)
  local session = make()
  local _, err = session:resume({ id = "../outside" }):wait(1000)
  eq(err.message, "AgentSDK: couldn't reopen the session: it isn't a saved session's id")
  eq(session.messages, {})
end

T["a damaged file isn't listed, and resuming it is an error"] = function()
  answer(text_reply("Hello"))
  ask(make(), "Hi")
  local id = list()[1].id
  vim.wait(200, function()
    return #files() == 1
  end)
  vim.fn.writefile({ "not json" }, files()[1])
  eq(list(), {})
  local _, err = make():resume({ id = id }):wait(1000)
  eq(err.message, "AgentSDK: couldn't reopen the session: its file is damaged")
end

T["resuming a file whose messages can't be replayed is an error, not a resume that never ends"] = function()
  store.save({ adapter = "claude", cwd = cwd, id = "ab", messages = { { role = "user", content = "Hi" } } })
  store.flush()
  vim.fn.writefile({ "{}", "[1]" }, files()[1])
  local _, err = make():resume({ id = "ab" }):wait(1000)
  eq(err.message, "AgentSDK: couldn't reopen the session: its file is damaged")
end

T["a session is listed while its file is still being written"] = function()
  local claude = adapter()
  store.save({ adapter = "claude", cwd = cwd, id = "ab", messages = { { role = "user", content = "Hi" } } })
  local past = vim.async
    .run(function()
      return sdk.past_sessions(claude)
    end)
    :wait(1000)
  eq(#past, 1)
  eq({ past[1].id, past[1].title }, { "ab", "Hi" })
end

T["closing a past_sessions() task as it opens a file still closes the file"] = function()
  local claude = adapter()
  store.save({ adapter = "claude", cwd = cwd, id = "ab", messages = { { role = "user", content = "Hi" } } })
  store.flush()

  local fs_close, fs_open = vim.uv.fs_close, vim.uv.fs_open
  MiniTest.finally(function()
    vim.uv.fs_close, vim.uv.fs_open = fs_close, fs_open
  end)
  local closed, opened = {}, {}
  vim.uv.fs_open = function(path, flags, mode, callback)
    return fs_open(path, flags, mode, function(err, fd)
      table.insert(opened, fd)
      callback(err, fd)
    end)
  end
  vim.uv.fs_close = function(fd, callback)
    table.insert(closed, fd)
    return fs_close(fd, callback)
  end

  vim.async
    .run(function()
      return sdk.past_sessions(claude)
    end)
    :close()
  vim.wait(1000, function()
    return #closed > 0
  end)

  eq(#opened, 1)
  eq(closed, opened)
end

---Check that a second save, which fails, leaves only the first copy
---@param write_partly fun(fs_write: function): function
local function check_failed_save(write_partly)
  local session = { adapter = "claude", cwd = cwd, id = "ab", messages = { { role = "user", content = "Hi" } } }
  store.save(session)
  store.flush()
  local file = files()[1]
  local saved = vim.fn.readfile(file)

  local fs_write = vim.uv.fs_write
  MiniTest.finally(function()
    vim.uv.fs_write = fs_write
  end)
  vim.uv.fs_write = write_partly(fs_write)
  session.messages = { { role = "user", content = "Lost" } }
  store.save(session)
  store.flush()

  eq(files(), { file })
  eq(vim.fn.readfile(file), saved)
end

T["a save cut short by a full disk keeps the last good copy, and nothing else"] = function()
  check_failed_save(function(fs_write)
    return function(fd, text, offset, callback)
      return fs_write(fd, text:sub(1, 10), offset, callback)
    end
  end)
end

T["a save cut short as Neovim exits keeps the last good copy, and nothing else"] = function()
  local finish_background_write
  check_failed_save(function(fs_write)
    return function(fd, text, offset, callback)
      if callback then
        -- Still going when `flush` gives up on it and writes the file itself
        finish_background_write = function()
          fs_write(fd, text, offset, callback)
        end
        return
      end
      return fs_write(fd, text:sub(1, 10), offset)
    end
  end)
  finish_background_write()
end

T["a session's title is the one it's listed by, and comes back when it's resumed"] = function()
  answer(text_reply("Hello"))
  local session = make()
  ask(session, "Why does login fail?\nHere's the log")
  local past = list()[1]
  eq(session.title, past.title)

  local seen = {}
  local resumed = make()
  resumed
    :resume({
      id = past.id,
      on = {
        title = function(data)
          seen[#seen + 1] = data.title
        end,
        done = function()
          seen[#seen + 1] = "done"
        end,
      },
    })
    :wait(1000)
  eq({ resumed.title, seen }, { past.title, { past.title, "done" } })
end

return T
