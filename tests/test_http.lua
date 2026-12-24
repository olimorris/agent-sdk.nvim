local Client = require("agentsdk.http").Client
local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local fake_http = dofile("tests/fake_http.lua")

local eq = MiniTest.expect.equality

local fake

local function stub(name)
  return fake_http.read("tests/stubs/" .. name)
end

local function anthropic(overrides)
  return vim.tbl_deep_extend(
    "force",
    { base = "anthropic", env = { api_key = "cmd:printf dummy-key" } },
    overrides or {}
  )
end

local function make(on, adapter)
  agentsdk.setup({ adapters = { anthropic = adapter or anthropic() } })
  return sdk.session({ adapter = sdk.adapter("anthropic"), on = on })
end

local function errors()
  local seen = {}
  return seen, {
    error = function(event)
      seen[#seen + 1] = event
    end,
  }
end

local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      fake = fake_http.install()
    end,
    post_case = function()
      fake.restore()
    end,
  },
})

T["the key from the user's cmd: reaches the headers, not the command line"] = function()
  fake.on_call = function(call)
    fake_http.deliver(call, stub("anthropic_text.txt"))
  end
  make():prompt({ content = "hi" }):wait(1000)

  local call = fake.calls[1]
  eq(call.headers_text:find("x-api-key: dummy-key", 1, true) ~= nil, true)
  eq(vim.tbl_contains(call.opts.raw, "dummy-key"), false)
  eq(call.opts.url, "https://api.anthropic.com/v1/messages")
end

T["a ${name} nested inside the parameters is sent as written"] = function()
  fake.on_call = function(call)
    fake_http.deliver(call, stub("anthropic_text.txt"))
  end
  make(nil, anthropic({ parameters = { metadata = { user_id = "${api_key}" } } })):prompt({ content = "hi" }):wait(1000)

  eq(fake.calls[1].body.metadata, { user_id = "${api_key}" })
end

---Collect the log's entries until the test ends
local function capture_log()
  local log = require("agentsdk.log")
  local format_func, level = log.format_func, vim.log.get_level(log)
  local entries = {}
  vim.log.set_format_func(log, function(min_level, entry_level, ...)
    if entry_level >= min_level then
      entries[#entries + 1] = { ... }
    end
  end)
  MiniTest.finally(function()
    vim.log.set_format_func(log, format_func)
    vim.log.set_level(log, level)
  end)
  return entries
end

local function logged(entries, message)
  return vim.tbl_filter(function(entry)
    return entry[1] == message
  end, entries)
end

T["a key in the URL reaches the request, not the debug log"] = function()
  local entries = capture_log()
  local url = "https://example.com/v1/messages?key=${api_key}"
  agentsdk.setup({ adapters = { anthropic = anthropic({ url = url }) }, log_level = "debug" })
  fake.on_call = function(call)
    fake_http.deliver(call, stub("anthropic_text.txt"))
  end
  sdk.session({ adapter = sdk.adapter("anthropic") }):prompt({ content = "hi" }):wait(1000)

  eq(fake.calls[1].opts.url, "https://example.com/v1/messages?key=dummy-key")
  eq(vim.inspect(entries):find("dummy-key", 1, true), nil)
  eq(logged(entries, "http request"), { { "http request", "anthropic", url } })
end

T["a key in the parameters reaches the request, not the trace log"] = function()
  local entries = capture_log()
  local parameters = { max_tokens = 100, user = "${api_key}" }
  agentsdk.setup({ adapters = { anthropic = anthropic({ parameters = parameters }) }, log_level = "trace" })
  fake.on_call = function(call)
    fake_http.deliver(call, stub("anthropic_text.txt"))
  end
  sdk.session({ adapter = sdk.adapter("anthropic") }):prompt({ content = "hi" }):wait(1000)

  local sent = fake.calls[1].body
  eq(sent.user, "dummy-key")
  eq(sent.max_tokens, 100)
  eq(vim.inspect(entries):find("dummy-key", 1, true), nil)

  local bodies = logged(entries, "http body")
  eq(#bodies, 1)
  eq(vim.json.decode(bodies[1][2]), vim.tbl_extend("force", sent, { user = "${api_key}" }))
end

T["a credential is masked as JSON escapes it"] = function()
  local key = 'dummy"100%\\key\nend'
  local masked = Client.mask_credentials({
    adapter = { env_replaced = { api_key = key } },
    body = vim.json.encode({ user = "id-" .. key }),
  })

  eq(masked, '{"user":"id-${api_key}"}')
end

T["a credential that contains another is masked whole"] = function()
  local masked = Client.mask_credentials({
    adapter = { env_replaced = { api_key = "dummy-key", prefix = "dummy" } },
    body = '{"team":"dummy","user":"dummy-key"}',
  })

  eq(masked, '{"team":"${prefix}","user":"${api_key}"}')
end

T["a key in the URL stays out of the debug log when the models are fetched"] = function()
  local entries = capture_log()
  local url = "https://example.com/${api_key}/v1/chat/completions"
  agentsdk.setup({
    adapters = { openai = { base = "openai", env = { api_key = "cmd:printf dummy-key" }, url = url } },
    log_level = "debug",
  })
  fake.on_get = function(call)
    call.opts.callback({ status = 200, headers = {}, body = '{"data":[]}', exit = 0 })
  end
  local session = sdk.session({ adapter = sdk.adapter("openai") })
  session:prompt({ content = "hi" })
  -- The fetch's last entry, so everything it logs is checked
  vim.wait(1000, function()
    return #logged(entries, "models fetch failed") > 0
  end)
  session:close()

  eq(fake.gets[1].opts.url, "https://example.com/dummy-key/v1/models")
  eq(#logged(entries, "models fetch failed"), 1)
  eq(vim.inspect(entries):find("dummy-key", 1, true), nil)
  eq(logged(entries, "http get"), { { "http get", "openai", url } })
end

T["the body and headers files are deleted once the request ends"] = function()
  fake.on_call = function(call)
    fake_http.deliver(call, stub("anthropic_text.txt"))
  end
  make():prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(vim.uv.fs_stat(fake.calls[1].body_path), nil)
  eq(vim.uv.fs_stat(fake.calls[1].headers_file), nil)
end

---Replace the headers file's write, and return a getter for its path
---@param replacement fun(fs_write: function, fd: integer, text: string, offset: integer, callback: function)
---@return fun(): string|nil
local function replace_headers_write(replacement)
  local fs_open, fs_write = vim.uv.fs_open, vim.uv.fs_write
  MiniTest.finally(function()
    vim.uv.fs_open, vim.uv.fs_write = fs_open, fs_write
  end)
  local headers_file
  vim.uv.fs_open = function(path, ...)
    if vim.endswith(path, ".headers") then
      headers_file = path
    end
    return fs_open(path, ...)
  end
  vim.uv.fs_write = function(fd, text, offset, callback)
    if text:find("dummy-key", 1, true) then
      return replacement(fs_write, fd, text, offset, callback)
    end
    return fs_write(fd, text, offset, callback)
  end
  return function()
    return headers_file
  end
end

---List the request bodies in Neovim's temp folder
---@return string[]
local function body_files()
  return vim.fn.glob(vim.fs.joinpath(vim.fs.dirname(vim.fn.tempname()), "*.json"), true, true)
end

T["stopping a reply while its headers file is being written leaves no body file"] = function()
  local before = body_files()
  local while_writing
  local task
  replace_headers_write(function(fs_write, fd, text, offset, callback)
    while_writing = body_files()
    task:close()
    fs_write(fd, text, offset, callback)
  end)
  task = make():prompt({ content = "hi" })
  task:pwait(1000)
  vim.wait(1000, function()
    return #body_files() == #before
  end)

  eq(#while_writing, #before + 1)
  eq(body_files(), before)
  eq(#fake.calls, 0)
end

T["stopping a reply while its headers file is being written leaves no headers file"] = function()
  local task
  local written = false
  local headers_file = replace_headers_write(function(fs_write, fd, text, offset, callback)
    task:close()
    fs_write(fd, text, offset, function(...)
      written = true
      callback(...)
    end)
  end)
  task = make():prompt({ content = "hi" })
  task:pwait(1000)
  eq(
    vim.wait(1000, function()
      return written
    end),
    true
  )
  vim.wait(1000, function()
    return vim.uv.fs_stat(headers_file()) == nil
  end)

  eq(vim.uv.fs_stat(headers_file()), nil)
  eq(#fake.calls, 0)
end

T["a headers file that's cut short is deleted, and ends the prompt in an error"] = function()
  local headers_file = replace_headers_write(function(fs_write, fd, text, offset, callback)
    fs_write(fd, text:sub(1, 20), offset, callback)
  end)
  local _, err = make():prompt({ content = "hi" }):wait(1000)
  vim.wait(1000, function()
    return vim.uv.fs_stat(headers_file()) == nil
  end)

  eq(err.message:find("only 20 of", 1, true) ~= nil, true)
  eq(vim.uv.fs_stat(headers_file()), nil)
  eq(#fake.calls, 0)
end

T["an HTTP error body becomes one error with the provider's message"] = function()
  fake.on_call = function(call)
    fake_http.deliver(
      call,
      '{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}',
      401
    )
  end
  local seen, on = errors()
  local _, err = make(on):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(err.message, "authentication_error: invalid x-api-key")
  eq(#seen, 1)
end

T["a curl failure becomes one error with stderr"] = function()
  fake.on_call = function(call)
    fake_http.fail(call, "Could not resolve host: api.anthropic.com")
  end
  local seen, on = errors()
  local _, err = make(on):prompt({ content = "hi" }):wait(1000)
  vim.wait(50)

  eq(err.message, "Could not resolve host: api.anthropic.com")
  eq(#seen, 1)
end

T["a failing cmd: ends the prompt in an error naming the command"] = function()
  local session = make(nil, anthropic({ env = { api_key = "cmd:echo locked >&2; exit 1" } }))
  local _, err = session:prompt({ content = "hi" }):wait(1000)

  eq(err.message, "AgentSDK: the command `echo locked >&2; exit 1` failed: locked")
  eq(#fake.calls, 0)
end

T["stopping a reply shuts the request down and ignores later output"] = function()
  local texts = {}
  local task
  fake.on_call = function(call)
    call.opts.stream('data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"a"}}')
    task:close()
    call.opts.stream('data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"b"}}')
  end
  task = make({
    text = function(event)
      texts[#texts + 1] = event.text
    end,
  }):prompt({ content = "hi" })
  task:pwait(1000)
  vim.wait(50)

  eq(texts, { "a" })
  eq(fake.calls[1].job.killed, true)
end

T["closing the session stops a running request"] = function()
  local session = make()
  local task = session:prompt({ content = "hi" })
  vim.wait(1000, function()
    return #fake.calls == 1
  end)
  session:close()
  task:pwait(1000)

  eq(fake.calls[1].job.killed, true)
end

T["stream = false sends one request and reads the whole body"] = function()
  fake.on_call = function(call)
    fake_http.deliver(
      call,
      '{"type":"message","role":"assistant","content":[{"type":"text","text":"Hi"}],"usage":{"input_tokens":3,"output_tokens":1}}'
    )
  end
  local reply = make():prompt({ content = "hi", stream = false }):wait(1000)

  eq(fake.calls[1].body.stream, nil)
  eq(fake.calls[1].opts.stream, nil)
  eq(reply.text, "Hi")
  eq(reply.usage, { input_tokens = 3, output_tokens = 1 })
end

---Run the real curl module, with `output` arriving in small, uneven chunks
local function curl_prints(output)
  fake.on_call = function(call)
    local system = vim.system
    vim.system = function(_, opts, on_exit)
      vim.schedule(function()
        for i = 1, #output, 7 do
          opts.stdout(nil, output:sub(i, i + 6))
        end
        opts.stdout(nil, nil)
        on_exit({ code = 0, signal = 0, stderr = "" })
      end)
      return { kill = function() end }
    end
    local ok, err = pcall(require("agentsdk.utils.curl").post, call.opts)
    vim.system = system
    assert(ok, err)
  end
end

local OK = "HTTP/2 200 \r\ncontent-type: text/event-stream\r\n\r\n"
-- With no final newline, so the next attempt's status line follows on the same line
local RATE_LIMITED =
  'HTTP/2 429 \r\nretry-after: 1\r\n\r\n{"type":"error","error":{"type":"rate_limit_error","message":"slow down"}}'
local TEXT_REPLY =
  '{"type":"message","role":"assistant","content":[{"type":"text","text":"Hi"}],"usage":{"input_tokens":3,"output_tokens":1}}'

T["a streamed line split across curl's output chunks is read whole"] = function()
  curl_prints(OK .. stub("anthropic_text.txt"))
  local texts = {}
  local reply = make({
      text = function(event)
        texts[#texts + 1] = event.text
      end,
    })
    :prompt({ content = "hi" })
    :wait(1000)

  eq(texts, { "Hello", ", world" })
  eq(reply.text, "Hello, world")
end

T["a retry that succeeds gives only its own reply"] = MiniTest.new_set({
  parametrize = { { true, stub("anthropic_text.txt"), "Hello, world" }, { false, TEXT_REPLY, "Hi" } },
}, {
  function(stream, body, text)
    curl_prints(RATE_LIMITED .. RATE_LIMITED .. "\n" .. OK .. body)
    local seen, on = errors()
    local reply = make(on):prompt({ content = "hi", stream = stream }):wait(1000)

    eq(seen, {})
    eq(reply.text, text)
  end,
})

T["a request that fails every retry ends in the last attempt's error"] = MiniTest.new_set({
  parametrize = { { true }, { false } },
}, {
  function(stream)
    -- With a final newline, as OpenAI sends
    curl_prints(RATE_LIMITED .. "\n" .. RATE_LIMITED:gsub("slow down", "still too fast") .. "\n")
    local seen, on = errors()
    local _, err = make(on):prompt({ content = "hi", stream = stream }):wait(1000)
    vim.wait(50)

    eq(err.message, "rate_limit_error: still too fast")
    eq(#seen, 1)
  end,
})

-- Hands the request the client built to the real curl module, with vim.system stubbed, and returns curl's args
local function curl_args(http)
  agentsdk.setup({ http = http, adapters = { anthropic = anthropic() } })
  local args
  fake.on_call = function(call)
    local system = vim.system
    vim.system = function()
      error("stubbed")
    end
    local ok, job = pcall(require("agentsdk.utils.curl").post, call.opts)
    vim.system = system
    args = ok and job.args or job
  end
  sdk.session({ adapter = sdk.adapter("anthropic") }):prompt({ content = "hi" }):wait(1000)
  return args
end

local function flag_value(args, flag)
  for i, arg in ipairs(args) do
    if arg == flag then
      return args[i + 1]
    end
  end
end

T["http.proxy sends every request through the proxy"] = function()
  eq(flag_value(curl_args({ proxy = "http://host:8080" }), "--proxy"), "http://host:8080")
  eq(vim.tbl_contains(curl_args(), "--proxy"), false)
end

T["http.allow_insecure skips certificate checks, and is off by default"] = function()
  eq(vim.tbl_contains(curl_args({ allow_insecure = true }), "--insecure"), true)
  eq(vim.tbl_contains(curl_args(), "--insecure"), false)
end

T["options"] = MiniTest.new_set()

T["options"]["thought_level comes and goes with the model, and sends no request"] = function()
  local lists = {}
  local session = make(
    {
      options = function(data)
        lists[#lists + 1] = #data.options
      end,
    },
    anthropic({
      models = { plain = {}, thinks = { opts = { can_reason = true } } },
      parameters = { model = "thinks", thought_level = "low" },
    })
  )
  session:connect():wait(1000)
  eq(session.options[2].value, "low")
  eq(session.options[2].choices[1], { value = "default", name = "default" })

  eq(session:set_option({ id = "thought_level", value = "max" }):wait(1000), true)
  eq(session:set_option({ id = "model", value = "plain" }):wait(1000), true)
  eq(#session.options, 1)
  eq((session:set_option({ id = "thought_level", value = "low" }):wait(1000)), false)
  eq(session:set_option({ id = "model", value = "thinks" }):wait(1000), true)
  eq(session.options[2].value, "max")
  eq({ lists, #fake.calls }, { { 2, 2, 1, 2 }, 0 })
end

T["options"]["an extension can replace the levels, or drop them"] = function()
  local function levels(value)
    local session = make(nil, anthropic({ thought_levels = value }))
    session:connect():wait(1000)
    return session.options[2] and #session.options[2].choices
  end
  eq({ levels(nil), levels({ "default", "low" }), levels(false) }, { 6, 2, nil })
end

T["options"]["every built-in adapter's levels start with default"] = function()
  for _, name in ipairs({ "anthropic", "gemini", "openai", "openai_responses" }) do
    eq(require("agentsdk.adapters.http." .. name).thought_levels[1], "default")
  end
end

return T
