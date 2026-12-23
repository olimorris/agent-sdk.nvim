--=============================================================================
-- GitHub Copilot - Ported from CodeCompanion's codecompanion/adapters/http/copilot/init.lua
--
-- An extension of `openai`, not an adapter of its own. A plugin can ask for `copilot` with no
-- setup. To change it, extend it in setup with:
--   adapters = { copilot = { base = require("agentsdk.extensions.copilot"), ... } }
--
-- Copilot has no wire format of its own. Each model speaks OpenAI Chat Completions or
-- OpenAI Responses, so the handlers below hand the format work to the `openai` and
-- `openai_responses` adapters and add Copilot's auth, model list and request tweaks
--=============================================================================
local adapter_utils = require("agentsdk.adapters.utils")
local models = require("agentsdk.extensions.copilot.models")
local token = require("agentsdk.extensions.copilot.token")

local version = vim.version()

local QUOTA_EXCEEDED = "Your Copilot quota has been exceeded for this conversation"

-- Copilot honours at most this many cache points in a request
local MAX_CACHE_POINTS = 4

---The adapter whose handlers do the format work for the model setup picked
---@param self agentsdk.HTTPAdapter
---@return agentsdk.HTTPAdapter
local function base(self)
  if self.temp and self.temp.endpoint == "responses" then
    return require("agentsdk.adapters.http.openai_responses")
  end
  return require("agentsdk.adapters.http.openai")
end

---@param self agentsdk.HTTPAdapter
---@param name string
---@param args? table
---@return any
local function delegate(self, name, args)
  local handler = require("agentsdk.adapters.http").get_handler({ adapter = base(self), name = name })
  if handler then
    return handler(self, args or {})
  end
end

---@param data string|table|nil
---@return table|nil
local function decode(data)
  local text = type(data) == "table" and data.body or data
  if type(text) ~= "string" or text == "" then
    return nil
  end
  local ok, json = pcall(vim.json.decode, adapter_utils.clean_streamed_data(text), { luanil = { object = true } })
  if ok and type(json) == "table" then
    return json
  end
end

---@param content any
---@return boolean
local function has_image(content)
  if type(content) ~= "table" then
    return false
  end
  for _, block in ipairs(content) do
    if type(block) == "table" and type(block.type) == "string" and block.type:find("image", 1, true) then
      return true
    end
  end
  return false
end

---How big a message is, to pick the ones worth caching
---@param message table
---@return number
local function size(message)
  local content = message.content
  if type(content) == "string" then
    return #content
  end
  if type(content) == "table" then
    local ok, encoded = pcall(vim.json.encode, content)
    return ok and #encoded or 0
  end
  return 0
end

---Whether Copilot refused the request over its quota
---@param data string|table|nil
---@return boolean
local function quota_exceeded(data)
  -- Only an error body or a line outside the stream's `data:` events is read, so a reply that
  -- mentions a quota isn't mistaken for one
  local text = data
  if type(data) == "table" then
    local status = tonumber(data.status)
    if status and status >= 200 and status < 300 then
      return false
    end
    text = data.body
  end
  if type(text) ~= "string" or vim.trim(text):find("^data:") then
    return false
  end
  local lower = text:lower()
  return lower:find("quota", 1, true) ~= nil and lower:find("exceeded", 1, true) ~= nil
end

---Shape the Chat Completions messages the way Copilot expects
---@param messages table[]
---@return table[]
local function shape_messages(messages)
  local merged = {}
  local i = 1
  while i <= #messages do
    local current = messages[i]

    -- Gemini 3 needs its reasoning back as `reasoning_text` and `reasoning_opaque`. Reasoning
    -- from elsewhere, e.g. the Responses endpoint, has no opaque data and is dropped
    if current.reasoning then
      local data = type(current.reasoning) == "table" and current.reasoning._data
      if type(data) == "table" and data.opaque then
        current.reasoning_text = current.reasoning.content
        current.reasoning_opaque = data.opaque
      end
      current.reasoning = nil
    end

    -- Copilot wants one assistant message carrying its text and its tool calls
    local following = messages[i + 1]
    if
      following
      and following.role == current.role
      and following.tool_calls
      and (following.content == nil or following.content == "")
    then
      current.tool_calls = following.tool_calls
      i = i + 1
    end

    merged[#merged + 1] = current
    i = i + 1
  end

  local scored = {}
  for index, message in ipairs(merged) do
    scored[#scored + 1] = { index = index, size = size(message) }
  end
  table.sort(scored, function(a, b)
    if a.size == b.size then
      return a.index < b.index
    end
    return a.size > b.size
  end)
  for j = 1, math.min(MAX_CACHE_POINTS, #scored) do
    merged[scored[j].index].copilot_cache_control = { type = "ephemeral" }
  end

  return merged
end

return {
  base = "openai",
  name = "copilot",
  formatted_name = "Copilot",
  type = "http",
  roles = {
    llm = "assistant",
    user = "user",
    tool = "tool",
  },
  opts = {
    reasoning = true,
    stream = true,
    tools = true,
    vision = true,
  },
  -- Setup points this at the endpoint the token and the model call for
  url = "https://api.githubcopilot.com/chat/completions",
  headers = {
    ["Content-Type"] = "application/json",
    ["Copilot-Integration-Id"] = "vscode-chat",
    ["Editor-Version"] = ("Neovim/%d.%d.%d"):format(version.major, version.minor, version.patch),
  },
  parameters = {},
  temp = {
    input_tokens = 0,
  },
  ---Connect without the `env` inherited from `openai`
  ---@param opts agentsdk.ConnectOpts
  ---@return agentsdk.Connection
  connect = function(opts)
    -- The Copilot token replaces the OpenAI key that `openai` reads, so no `env` is resolved. Merging
    -- can't drop the inherited `env`, and the models fetch resolves it before any handler runs
    opts.adapter.env = nil
    return require("agentsdk.http").connect(opts)
  end,
  -- GitHub picks the model
  model = "auto",
  models = {
    auto = vim.deepcopy(models.AUTO),
  },
  handlers = {
    lifecycle = {
      ---Exchange the GitHub token, then pick the endpoint and features for the model
      ---@async
      ---@param self agentsdk.HTTPAdapter
      ---@return boolean ok, string|nil err
      setup = function(self)
        local copilot, err = token.get()
        if not copilot then
          return false, err
        end
        local api = token.api_base(copilot)
        self.headers.Authorization = "Bearer " .. copilot.token

        local fetched, fetch_err = models.get({ base = api, headers = self.headers, token = copilot })
        if fetched then
          self.models = vim.tbl_deep_extend("force", vim.deepcopy(fetched), self.models or {})
        else
          require("agentsdk.log").debug("copilot: models fetch failed", fetch_err)
        end

        local choice = adapter_utils.model_choice(self) or {}
        self.temp.endpoint = choice.endpoint == "responses" and "responses" or "completions"
        self.url = api .. (self.temp.endpoint == "responses" and "/responses" or "/chat/completions")
        if self.temp.endpoint == "responses" then
          -- Nothing is kept on Copilot's side, so every request sends the whole history
          if self.parameters.store == nil then
            self.parameters.store = false
          end
        end

        local opts = choice.opts or {}
        if opts.can_stream == false then
          self.opts.stream = false
        end
        if opts.can_use_tools == false then
          self.opts.tools = false
        end

        delegate(self, "setup")

        if opts.has_vision == false then
          self.opts.vision = false
        end
        if not self.opts.stream then
          self.parameters.stream = nil
          self.parameters.stream_options = nil
        end

        return true
      end,

      ---@param self agentsdk.HTTPAdapter
      ---@param args { data: table }
      on_exit = function(self, args)
        -- Copilot rejected the token, so the next request exchanges a new one
        local status = type(args.data) == "table" and args.data.status
        if status == 401 then
          token.clear()
        end
        return delegate(self, "on_exit", args)
      end,

      ---@async
      ---@param self agentsdk.HTTPAdapter
      ---@return string[]|nil ids, string|nil err
      fetch_models = function(self)
        local copilot, err = token.get()
        if not copilot then
          return nil, err
        end
        local headers = vim.deepcopy(self.headers or {})
        local fetched, fetch_err = models.get({ base = token.api_base(copilot), headers = headers, token = copilot })
        if not fetched then
          return nil, fetch_err
        end
        return vim.tbl_keys(fetched)
      end,
    },

    request = {
      build_parameters = function(self, args)
        local params = delegate(self, "build_parameters", args) or {}
        -- GitHub picks the model on the user's behalf, so it's left out
        if adapter_utils.model(self) == "auto" then
          params.model = nil
        end
        return params
      end,

      build_messages = function(self, args)
        local messages = args.messages or {}
        for _, m in ipairs(messages) do
          if has_image(m.content) then
            self.headers["X-Initiator"] = "user"
            self.headers["Copilot-Vision-Request"] = "true"
            break
          end
        end
        local last = messages[#messages]
        if last and last.role == self.roles.tool then
          -- Marks a tool result going back, which doesn't count as a premium request
          self.headers["X-Initiator"] = "agent"
        end

        local result = delegate(self, "build_messages", args) or {}
        if result.messages then
          result.messages = shape_messages(result.messages)
        end
        return result
      end,

      build_tools = function(self, args)
        return delegate(self, "build_tools", args)
      end,

      build_reasoning = function(self, args)
        if self.temp.endpoint == "responses" then
          return delegate(self, "build_reasoning", args)
        end

        local content = vim
          .iter(args.data)
          :map(function(item)
            return item.content
          end)
          :filter(function(item)
            return item ~= nil
          end)
          :join("")
        local opaque
        for _, item in ipairs(args.data) do
          opaque = item.opaque or opaque
        end
        if content == "" and not opaque then
          return nil
        end
        return { content = content, _data = opaque and { opaque = opaque } or nil }
      end,
    },

    response = {
      parse_chat = function(self, args)
        if quota_exceeded(args.data) then
          return { status = "error", output = QUOTA_EXCEEDED }
        end
        return delegate(self, "parse_chat", args)
      end,

      ---Gemini 3 on Copilot sends reasoning that must go back with the next request
      parse_meta = function(self, args)
        local data = args.data
        local extra = data.extra
        if not extra then
          return data
        end
        if extra.reasoning_text then
          data.output.reasoning = data.output.reasoning or {}
          data.output.reasoning.content = extra.reasoning_text
        end
        if extra.reasoning_opaque then
          data.output.reasoning = data.output.reasoning or {}
          data.output.reasoning.opaque = extra.reasoning_opaque
        end
        if data.output.content == "" then
          data.output.content = nil
        end
        return data
      end,

      parse_tokens = function(self, args)
        -- The base adapter keeps the cached counts in `usage`, which `copilot_usage` can leave out
        local base_total = delegate(self, "parse_tokens", args)
        local json = decode(args.data)
        local usage = json and (json.copilot_usage or (type(json.response) == "table" and json.response.copilot_usage))
        local details = type(usage) == "table" and usage.token_details
        if type(details) == "table" and #details > 0 then
          local total, input = 0, 0
          local cache_read, cache_write
          for _, detail in ipairs(details) do
            local count = tonumber(detail.token_count) or 0
            total = total + count
            local kind = type(detail.token_type) == "string" and detail.token_type:lower() or ""
            if kind:find("input", 1, true) or kind:find("prompt", 1, true) then
              input = input + count
            elseif kind == "cache_read" then
              cache_read = (cache_read or 0) + count
            elseif kind == "cache_write" then
              cache_write = (cache_write or 0) + count
            end
          end
          -- The session reports output tokens as the total minus this. The cached tokens have rows of their own
          self.temp.input_tokens = input + (cache_read or 0) + (cache_write or 0)
          self.temp.cache_read_input_tokens = cache_read or self.temp.cache_read_input_tokens
          self.temp.cache_creation_input_tokens = cache_write or self.temp.cache_creation_input_tokens
          return total
        end
        return base_total
      end,
    },

    tools = {
      format_calls = function(self, args)
        return delegate(self, "format_calls", args)
      end,
    },
  },
}
