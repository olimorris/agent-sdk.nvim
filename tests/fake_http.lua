local Client = require("agentsdk.http").Client

local M = {}

local function read(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

M.read = function(path)
  return assert(read(path))
end

---Swap curl for a fake that records each request and lets the test answer it
function M.install()
  -- POSTs land in `calls` and go to `on_call`; GETs land in `gets` and go to `on_get`, or fail when it's unset
  local post = Client.static.methods.post
  local original = post.default
  local get = Client.static.methods.get
  local original_get = get.default
  local fake = { calls = {}, gets = {} }

  get.default = function(opts)
    local job = {}
    function job.shutdown()
      job.killed = true
    end
    local headers_file = opts.raw[#opts.raw]:sub(2)
    local call = { opts = opts, job = job, headers_text = read(headers_file), headers_file = headers_file }
    fake.gets[#fake.gets + 1] = call
    vim.schedule(function()
      if fake.on_get then
        fake.on_get(call, #fake.gets)
      else
        M.fail(call, "no models in tests")
      end
    end)
    return job
  end

  post.default = function(opts)
    local job = {}
    function job.shutdown()
      job.killed = true
    end

    local headers_file = opts.raw[#opts.raw]:sub(2)
    local call = {
      opts = opts,
      job = job,
      body_path = opts.body_file,
      body = vim.json.decode(read(opts.body_file)),
      headers_text = read(headers_file),
      headers_file = headers_file,
      insecure = opts.insecure,
      proxy = opts.proxy,
      url = opts.url,
    }
    fake.calls[#fake.calls + 1] = call
    if fake.on_call then
      vim.schedule(function()
        fake.on_call(call, #fake.calls)
      end)
    end
    return job
  end

  function fake.restore()
    post.default = original
    get.default = original_get
  end

  return fake
end

---Answer a call as curl would: any streamed lines, then the whole response
---@param call table
---@param text string
---@param status? number
function M.deliver(call, text, status)
  if call.opts.stream then
    for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
      call.opts.stream(line)
    end
  end
  call.opts.callback({ status = status or 200, headers = {}, body = text, exit = 0 })
end

---@param call table
---@param stderr string
function M.fail(call, stderr)
  call.opts.on_error({ message = stderr, stderr = stderr, exit = 7 })
end

return M
