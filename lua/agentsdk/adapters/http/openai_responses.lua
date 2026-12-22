--=============================================================================
-- OpenAI Responses - Ported from CodeCompanion's codecompanion/adapters/http/openai.lua
--=============================================================================
local adapter_utils = require("agentsdk.adapters.utils")
local parameters = require("agentsdk.adapters.parameters")
local tool_formats = require("agentsdk.adapters.tools")

---Opaque `_data` is tagged with the API format that wrote it, so another adapter's is never sent
local FORMAT = "openai_responses"

-- The events that end a streamed response, each carrying the whole response
local FINAL_EVENTS = { ["response.completed"] = true, ["response.incomplete"] = true }

---Decode a streamed line or a whole response
---@param data string|table
---@return table|nil
local function decode(data)
  if not data or data == "" then
    return nil
  end
  local ok, json = pcall(vim.json.decode, adapter_utils.clean_streamed_data(data), { luanil = { object = true } })
  if ok and type(json) == "table" then
    return json
  end
end

---Get the whole response from a non-streamed body or a streamed final event
---@param json table
---@return table|nil
local function whole_response(json)
  if json.object == "response" then
    return json
  end
  if FINAL_EVENTS[json.type] and type(json.response) == "table" then
    return json.response
  end
end

---Read the reasoning, function calls and text from a response's `output`
---@param output table[]
---@param tools? table
---@return { content: string|nil, reasoning: table|nil }
local function read_output(output, tools)
  local reasoning, content = nil, nil

  for _, item in ipairs(output or {}) do
    if item.type == "reasoning" then
      -- With `store = false`, the encrypted content is all the API has to resolve the reasoning next time
      reasoning = reasoning or {}
      reasoning.id = item.id
      reasoning.encrypted_content = item.encrypted_content
      for _, block in ipairs(item.summary or {}) do
        if block.type == "summary_text" then
          reasoning.text = reasoning.text and (reasoning.text .. "\n\n" .. block.text) or block.text
        end
      end
    elseif item.type == "function_call" and tools and (item.status == nil or item.status == "completed") then
      table.insert(tools, {
        _index = #tools + 1,
        -- The call_id pairs the call with its function_call_output. The item's own id isn't needed
        id = item.call_id or item.id,
        type = "function",
        ["function"] = {
          name = item.name,
          arguments = item.arguments or "",
        },
      })
    elseif item.type == "message" then
      for _, block in ipairs(item.content or {}) do
        if block.type == "output_text" then
          content = (content or "") .. block.text
        end
      end
    end
  end

  return { reasoning = reasoning, content = content }
end

---@type agentsdk.HTTPAdapter
return {
  name = "openai_responses",
  formatted_name = "OpenAI Responses",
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
  url = "https://api.openai.com/v1/responses",
  env = {
    api_key = "OPENAI_API_KEY",
  },
  headers = {
    ["Content-Type"] = "application/json",
    Authorization = "Bearer ${api_key}",
  },
  parameters = {
    -- Nothing is kept on OpenAI's side, so every request sends the whole history
    store = false,
  },
  temp = {
    input_tokens = 0,
  },
  model = "gpt-5.6-luna",
  models = {
    -- Frontier models
    ["gpt-5.6-sol"] = {
      formatted_name = "GPT 5.6 Sol",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.6-terra"] = {
      formatted_name = "GPT 5.6 Terra",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.6-luna"] = {
      formatted_name = "GPT 5.6 Luna",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },

    -- Older models
    ["gpt-5.5-pro"] = {
      formatted_name = "GPT 5.5 Pro",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.5"] = {
      formatted_name = "GPT 5.5",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.4-pro"] = {
      formatted_name = "GPT 5.4 Pro",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.4"] = {
      formatted_name = "GPT 5.4",
      meta = { context_window = 1050000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.4-mini"] = {
      formatted_name = "GPT 5.4 Mini",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.4-nano"] = {
      formatted_name = "GPT 5.4 Nano",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5"] = {
      formatted_name = "GPT 5",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5-mini"] = {
      formatted_name = "GPT 5 Mini",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5-nano"] = {
      formatted_name = "GPT 5 Nano",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-4.1"] = {
      formatted_name = "GPT 4.1",
      meta = { context_window = 1047576 },
      opts = { has_vision = true },
    },

    -- Codex models
    ["gpt-5.3-codex"] = {
      formatted_name = "GPT 5.3 Codex",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.2-codex"] = {
      formatted_name = "GPT 5.2 Codex",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.1-codex-max"] = {
      formatted_name = "GPT 5.1 Codex Max",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5.1-codex"] = {
      formatted_name = "GPT 5.1 Codex",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gpt-5-codex"] = {
      formatted_name = "GPT 5 Codex",
      meta = { context_window = 400000 },
      opts = { can_reason = true, has_vision = true },
    },

    -- ChatGPT models
    ["gpt-5-chat-latest"] = {
      formatted_name = "GPT 5 Chat",
      opts = { has_vision = true },
    },
  },
  -- Not every model takes every level
  -- Ref: https://platform.openai.com/docs/guides/reasoning
  thought_levels = { "default", "none", "minimal", "low", "medium", "high", "xhigh", "max" },
  handlers = {
    lifecycle = {
      setup = function(self)
        self.opts.vision = true

        local model_opts = adapter_utils.model_choice(self)
        if type(model_opts) == "table" and model_opts.opts then
          self.opts = vim.tbl_deep_extend("force", self.opts, model_opts.opts)
          if not model_opts.opts.has_vision then
            self.opts.vision = false
          end
        end

        if self.opts and self.opts.stream then
          self.parameters.stream = true
        end

        return true
      end,
    },

    request = {
      build_parameters = function(self, args)
        local model = adapter_utils.model_choice(self)
        local params = parameters.translate({ model = model, params = args.params, target = "openai_responses" })

        if model and model.opts and model.opts.can_reason then
          -- Ref: https://platform.openai.com/docs/guides/reasoning#encrypted-reasoning-items
          params.include = params.include or { "reasoning.encrypted_content" }
          -- Without a summary, the API streams no reasoning text
          -- Ref: https://platform.openai.com/docs/guides/reasoning#reasoning-summaries
          params.reasoning = params.reasoning or {}
          if params.reasoning.summary == nil then
            params.reasoning.summary = "auto"
          end
        else
          params.reasoning = nil
          params.include = nil
        end

        return params
      end,

      build_messages = function(self, args)
        -- Ref: https://platform.openai.com/docs/guides/migrate-to-responses
        local instructions = vim
          .iter(args.messages)
          :filter(function(m)
            return m.role == "system" and type(m.content) == "string" and m.content ~= ""
          end)
          :map(function(m)
            return m.content
          end)
          :totable()

        -- Like Anthropic, each kind of content is its own item in `input`
        local input = {}
        for _, m in ipairs(args.messages) do
          if m.role == "system" then
            goto continue
          end

          -- Reasoning comes first. Reasoning another adapter wrote has no encrypted content
          -- to resolve it, and is dropped
          local data = m.reasoning and m.reasoning._data
          if type(data) == "table" and data.format == FORMAT and data.encrypted_content then
            local summary = {}
            if m.reasoning.content and m.reasoning.content ~= "" then
              summary = { { type = "summary_text", text = m.reasoning.content } }
            end
            table.insert(input, {
              type = "reasoning",
              id = data.id,
              encrypted_content = data.encrypted_content,
              summary = summary,
            })
          end

          if m.role == self.roles.tool then
            table.insert(input, {
              type = "function_call_output",
              call_id = m.tools and m.tools.call_id or nil,
              output = m.content,
            })
          else
            local calls = m.tools and m.tools.calls or {}
            if m.content ~= nil and m.content ~= "" or #calls == 0 then
              table.insert(input, { role = m.role, content = m.content })
            end
            for _, call in ipairs(calls) do
              table.insert(input, {
                type = "function_call",
                call_id = adapter_utils.pairing_id(call),
                name = call["function"].name,
                arguments = call["function"].arguments,
              })
            end
          end

          ::continue::
        end

        return {
          instructions = #instructions > 0 and table.concat(instructions, "\n") or nil,
          input = input,
        }
      end,

      build_tools = function(self, args)
        if not self.opts.tools then
          return nil
        end
        return { tools = tool_formats.translate({ format = "openai_responses", tools = args.tools }) }
      end,

      build_reasoning = function(self, args)
        local content = vim
          .iter(args.data)
          :map(function(item)
            return item.content
          end)
          :filter(function(item)
            return item ~= nil
          end)
          :join("")

        -- The id and encrypted content arrive once, with the whole response
        local id, encrypted_content
        for _, item in ipairs(args.data) do
          id = item.id or id
          encrypted_content = item.encrypted_content or encrypted_content
        end

        if content == "" and not encrypted_content then
          return nil
        end

        return {
          content = content,
          -- Tagged even without encrypted content, so other adapters know the reasoning isn't theirs
          _data = { format = FORMAT, id = id, encrypted_content = encrypted_content },
        }
      end,
    },

    response = {
      parse_tokens = function(self, args)
        local json = decode(args.data)
        local response = json and whole_response(json)
        local usage = response and response.usage
        if type(usage) == "table" then
          -- The session reports output tokens as the total minus this
          self.temp.input_tokens = usage.input_tokens or 0
          local details = usage.input_tokens_details or {}
          self.temp.cache_read_input_tokens = details.cached_tokens
          self.temp.cache_creation_input_tokens = details.cache_write_tokens
          return usage.total_tokens or ((usage.input_tokens or 0) + (usage.output_tokens or 0))
        end
      end,

      parse_chat = function(self, args)
        local json = decode(args.data)
        if not json then
          return nil
        end

        local output
        local response = whole_response(json)
        if response then
          local read = read_output(response.output, args.tools)
          output = {}
          if read.reasoning then
            output.reasoning = {
              id = read.reasoning.id,
              encrypted_content = read.reasoning.encrypted_content,
              -- A streamed reply sent this text as deltas already
              content = not self.opts.stream and read.reasoning.text or nil,
            }
          end
          -- A streamed reply sent its text as deltas already
          if not self.opts.stream then
            output.content = read.content
          end
        elseif json.type == "response.output_text.delta" then
          output = { content = json.delta or "" }
        elseif json.type == "response.reasoning_summary_text.delta" then
          output = { reasoning = { content = json.delta or "" } }
        end

        if not output or vim.tbl_isempty(output) then
          return nil
        end

        output.role = self.roles.llm
        return { status = "success", output = output }
      end,
    },

    tools = {
      format_calls = function(self, args)
        -- Ref: https://platform.openai.com/docs/guides/function-calling?api-mode=responses#handling-function-calls
        return args.tools
      end,
    },
  },
}
