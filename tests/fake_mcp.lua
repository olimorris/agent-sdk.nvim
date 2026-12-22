-- An MCP server, run by the tests as `nvim -l tests/fake_mcp.lua` so they cover a real process
-- MCP_LIST names the tools it offers, MCP_ERA picks how it speaks, and MCP_LOG is a file that gets every line it's sent
local era, path = os.getenv("MCP_ERA") or "modern", os.getenv("MCP_LOG")

local function send(message)
  message.jsonrpc = "2.0"
  io.stdout:write(vim.json.encode(message), "\n")
  io.stdout:flush()
end

-- Agents reject a result that leaves out what its version requires
local function result(id, fields)
  if era == "modern" then
    fields = vim.tbl_extend("keep", fields, { cacheScope = "private", resultType = "complete", ttlMs = 0 })
  end
  send({ id = id, result = fields })
end

local function record(line)
  local file = assert(io.open(path, "a"))
  file:write(line, "\n")
  file:close()
end

local legacy, initialized = era == "legacy" or era == "silent", false

local PAGES = {
  first = {
    nextCursor = "",
    tools = { { name = "echo", description = "Repeat text", inputSchema = { type = "object" } } },
  },
  [""] = { tools = { { name = "env", title = "Read a variable", inputSchema = { type = "object" } } } },
}

local TOOLS = {
  ["db.read"] = function()
    return { content = { { type = "text", text = "2 rows" } } }
  end,
  echo = function(arguments)
    return {
      content = { { type = "text", text = arguments.text }, { type = "image", data = "", mimeType = "image/png" } },
    }
  end,
  env = function()
    return { content = { { type = "text", text = tostring(os.getenv("MCP_SECRET")) } } }
  end,
  fail = function()
    return { content = { { type = "text", text = "no such page" } }, isError = true }
  end,
  structured = function()
    return { content = {}, structuredContent = { rows = 2 } }
  end,
}

local function on_request(message)
  local id, method, params = message.id, message.method, message.params or {}
  local modern = type(params._meta) == "table" and params._meta["io.modelcontextprotocol/protocolVersion"] ~= nil
  if method == "server/discover" and era == "silent" then
    return
  elseif method == "server/discover" then
    if era == "modern" then
      return result(id, { capabilities = { tools = vim.empty_dict() }, supportedVersions = { "2026-07-28" } })
    elseif era == "future" then
      local data = { supported = { "2030-01-01" }, requested = "2026-07-28" }
      return send({ id = id, error = { code = -32022, message = "Unsupported protocol version", data = data } })
    end
    return send({ id = id, error = { code = -32602, message = "Invalid request parameters" } })
  elseif method == "initialize" and legacy then
    send({ id = "s1", method = "ping" })
    return send({
      id = id,
      result = {
        protocolVersion = params.protocolVersion,
        capabilities = { tools = vim.empty_dict() },
        serverInfo = { name = "fake", version = "1" },
      },
    })
  elseif legacy and not initialized or era == "modern" and not modern then
    return send({ id = id, error = { code = -32600, message = "Not ready" } })
  elseif method == "tools/list" and os.getenv("MCP_LIST") then
    local listed = vim.tbl_map(function(name)
      return { name = name, inputSchema = { type = "object" } }
    end, vim.split(os.getenv("MCP_LIST"), ","))
    return result(id, { tools = listed })
  elseif method == "tools/list" then
    return result(id, PAGES[params.cursor or "first"])
  elseif method == "tools/call" and params.name == "crash" then
    io.stderr:write("out of memory\n")
    os.exit(3)
  elseif method == "tools/call" and TOOLS[params.name] then
    return result(id, TOOLS[params.name](params.arguments))
  elseif method == "tools/call" and params.name ~= "hang" then
    return send({ id = id, error = { code = -32602, message = "Unknown tool: " .. params.name } })
  end
end

for line in io.lines() do
  record(line)
  local message = vim.json.decode(line)
  if message.method == "notifications/initialized" then
    initialized = true
  elseif message.method and message.id then
    on_request(message)
  end
end
record("EOF")
