--=============================================================================
-- Gemini - Ported from CodeCompanion's codecompanion/adapters/http/gemini.lua
-- Ref: https://ai.google.dev/gemini-api/docs/interactions-overview
--=============================================================================
local adapter_utils = require("agentsdk.adapters.utils")
local parameters = require("agentsdk.adapters.parameters")
local tool_formats = require("agentsdk.adapters.tools")

---Extract the first complete JSON object from a potentially concatenated string
---@param args string
---@return string
local function fix_concatenated_args(args)
  -- Gemini has a bug where multiple JSON objects get concatenated
  -- Ref: https://github.com/olimorris/codecompanion.nvim/issues/2620
  local ok = pcall(vim.json.decode, args)
  if ok then
    return args
  end

  local depth = 0
  local escaped = false
  local in_string = false

  for i = 1, #args do
    local char = args:sub(i, i)

    if escaped then
      escaped = false
    elseif char == "\\" and in_string then
      escaped = true
    elseif char == '"' then
      in_string = not in_string
    elseif not in_string then
      if char == "{" then
        depth = depth + 1
      elseif char == "}" then
        depth = depth - 1
        if depth == 0 and i < #args then
          return args:sub(1, i)
        end
      end
    end
  end

  return args
end

---Decode a JSON arguments string to a table, applying concatenation fix
---@param args string|table
---@return table
local function decode_args(args)
  local decoded = {}
  if type(args) == "table" then
    decoded = args
  elseif type(args) == "string" and args ~= "" then
    local ok, value = pcall(vim.json.decode, fix_concatenated_args(args))
    if ok and type(value) == "table" then
      decoded = value
    end
  end
  -- An empty table would be sent as [], which Gemini rejects as arguments
  return next(decoded) == nil and vim.empty_dict() or decoded
end

---Join the `text` blocks of a content/summary array into a single string
---@param blocks? table
---@return string|nil
local function join_text_blocks(blocks)
  local text
  for _, block in ipairs(blocks or {}) do
    if block.type == "text" then
      text = (text or "") .. block.text
    end
  end
  return text
end

---Gemini sends an empty signature when it has none
---@param signature? string
---@return string|nil
local function non_empty(signature)
  return type(signature) == "string" and signature ~= "" and signature or nil
end

---Opaque `_data` is tagged with the API format that wrote it, so another adapter's is never sent
local FORMAT = "gemini"

---Gemini's documented stand-in for a call it didn't sign, such as one from another provider's history
---Ref: https://ai.google.dev/gemini-api/docs/thought-signatures
local PLACEHOLDER_SIGNATURE = "skip_thought_signature_validator"

---The `_data` this adapter wrote, or nil
---@param data? table
---@return table|nil
local function own(data)
  return type(data) == "table" and data.format == FORMAT and data or nil
end

---@type agentsdk.HTTPAdapter
return {
  name = "gemini",
  formatted_name = "Gemini",
  type = "http",
  roles = {
    llm = "model",
    user = "user",
  },
  opts = {
    reasoning = true,
    stream = true,
    tools = true,
    vision = true,
  },
  url = "https://generativelanguage.googleapis.com/v1beta/interactions${stream}",
  env = {
    api_key = "GEMINI_API_KEY",
    stream = function(self)
      if self.opts.stream then
        return "?alt=sse"
      end
      return ""
    end,
  },
  headers = {
    ["Content-Type"] = "application/json",
    ["x-goog-api-key"] = "${api_key}",
  },
  parameters = {
    -- Use the stateless endpoint
    store = false,
  },
  temp = {
    input_tokens = 0,
  },
  model = "gemini-3.1-pro-preview",
  models = {
    -- Gemini 3
    ["gemini-3.1-pro-preview"] = {
      formatted_name = "Gemini 3.1 Pro",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gemini-3.5-flash"] = {
      formatted_name = "Gemini 3.5 Flash",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gemini-3.1-flash-lite-preview"] = {
      formatted_name = "Gemini 3.1 Flash Lite",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gemini-3-flash-preview"] = {
      formatted_name = "Gemini 3 Flash",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },

    -- Gemini 2.5
    ["gemini-2.5-pro"] = {
      formatted_name = "Gemini 2.5 Pro",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gemini-2.5-flash"] = {
      formatted_name = "Gemini 2.5 Flash",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },
    ["gemini-2.5-flash-lite"] = {
      formatted_name = "Gemini 2.5 Flash Lite",
      meta = { context_window = 1048576 },
      opts = { can_reason = true, has_vision = true },
    },
  },
  -- Not every model takes every level
  -- Ref: https://aistudio.google.com/docs/thinking
  thought_levels = { "default", "minimal", "low", "medium", "high", "xhigh" },
  handlers = {
    lifecycle = {
      setup = function(self)
        local model_opts = adapter_utils.model_choice(self)
        if model_opts and model_opts.opts then
          self.opts = vim.tbl_deep_extend("force", self.opts, model_opts.opts)
          if not model_opts.opts.has_vision then
            self.opts.vision = false
          end
        end

        if self.opts and self.opts.stream then
          self.parameters.stream = true
        end

        -- The step type at each stream index, so a `step.delta` event knows whether it belongs to a thought
        self.temp.step_types = {}

        return true
      end,

      on_exit = function(self)
        self.temp.step_types = {}
      end,
    },

    request = {
      build_parameters = function(self, args)
        local model = adapter_utils.model_choice(self)
        local params = parameters.translate({ model = model, params = args.params, target = "gemini" })

        if model and model.opts and model.opts.can_reason then
          -- Ask for thought summaries, so reasoning carries text
          -- Ref: https://ai.google.dev/gemini-api/docs/thinking
          params.generation_config = params.generation_config or {}
          if params.generation_config.thinking_summaries == nil then
            params.generation_config.thinking_summaries = "auto"
          end
        elseif type(params.generation_config) == "table" then
          params.generation_config.thinking_summaries = nil
        end

        return params
      end,

      build_messages = function(self, args)
        local messages = args.messages
        local system_parts = {}
        local input = {}
        -- The SDK's tool messages hold only the call's id, and Gemini wants its name too
        local call_names = {}

        for _, m in ipairs(messages) do
          if m.role == "system" then
            if m.content and m.content ~= "" then
              table.insert(system_parts, m.content)
            end

          -- Tool result -> function_result
          elseif m.role == "tool" and m.tools then
            local content = m.content
            if type(content) ~= "string" then
              content = vim.json.encode(content)
            end

            table.insert(input, {
              type = "function_result",
              name = m.tools.name or call_names[m.tools.call_id],
              call_id = m.tools.call_id,
              result = { { type = "text", text = content } },
            })

          -- LLM turn -> thought, model_output and function_call steps
          elseif m.role == self.roles.llm then
            -- Reasoning another adapter wrote has no Gemini signature, and is dropped
            local data = m.reasoning and own(m.reasoning._data)
            local signature = data and non_empty(data.signature)
            if signature then
              local summary = m.reasoning.content
              table.insert(input, {
                type = "thought",
                signature = signature,
                summary = summary and summary ~= "" and { { type = "text", text = summary } } or nil,
              })
            end

            if m.content and m.content ~= "" then
              table.insert(input, {
                type = "model_output",
                content = { { type = "text", text = m.content } },
              })
            end

            if m.tools and m.tools.calls then
              for _, call in ipairs(m.tools.calls) do
                call_names[call.id] = call["function"].name
                table.insert(input, {
                  type = "function_call",
                  id = call.id,
                  name = call["function"].name,
                  arguments = decode_args(call["function"].arguments),
                  -- Gemini 3 rejects a call without a signature
                  signature = own(call._data) and non_empty(call._data.signature) or PLACEHOLDER_SIGNATURE,
                })
              end
            end

          -- Regular user turn
          else
            table.insert(input, { type = "user_input", content = m.content })
          end
        end

        local result = { input = input }

        if #system_parts > 0 then
          result.system_instruction = table.concat(system_parts, "\n\n")
        end

        return result
      end,

      build_tools = function(self, args)
        if not self.opts.tools then
          return nil
        end
        return { tools = tool_formats.translate({ format = "gemini", tools = args.tools }) }
      end,

      build_reasoning = function(self, args)
        local data = args.data
        local content = vim
          .iter(data)
          :map(function(item)
            return item.content
          end)
          :filter(function(item)
            return item ~= nil
          end)
          :join("")

        local signature
        for _, item in ipairs(data) do
          if non_empty(item.signature) then
            signature = (signature or "") .. item.signature
          end
        end

        if content == "" and not signature then
          return nil
        end

        return {
          content = content,
          _data = {
            format = FORMAT,
            signature = signature,
          },
        }
      end,
    },

    response = {
      parse_tokens = function(self, args)
        local data = args.data
        if not data or data == "" then
          return nil
        end

        local ok, json = pcall(vim.json.decode, adapter_utils.clean_streamed_data(data), { luanil = { object = true } })
        if not ok or type(json) ~= "table" then
          return nil
        end

        local usage
        if not self.opts.stream then
          usage = json.usage
        elseif json.event_type == "interaction.completed" and json.interaction then
          usage = json.interaction.usage
        end

        if type(usage) == "table" and usage.total_tokens then
          self.temp.input_tokens = usage.total_input_tokens or 0
          -- Gemini has no count for cache writes
          self.temp.cache_read_input_tokens = usage.total_cached_tokens
          return usage.total_tokens
        end
      end,

      parse_chat = function(self, args)
        local data = args.data
        local tools = args.tools
        if not data or data == "" then
          return nil
        end

        if not self.opts.stream then
          local ok, json =
            pcall(vim.json.decode, adapter_utils.clean_streamed_data(data), { luanil = { object = true } })
          if not ok or type(json) ~= "table" or not json.steps then
            return nil
          end

          local reasoning = {}
          local content
          local tool_index = 0

          for _, step in ipairs(json.steps) do
            if step.type == "thought" then
              reasoning.content = join_text_blocks(step.summary)
              reasoning.signature = non_empty(step.signature)
            elseif step.type == "model_output" then
              content = (content or "") .. (join_text_blocks(step.content) or "")
            elseif step.type == "function_call" and tools then
              tool_index = tool_index + 1
              table.insert(tools, {
                _index = tool_index,
                id = step.id,
                name = step.name,
                args = step.arguments,
                signature = step.signature,
              })
            end
          end

          return {
            status = "success",
            output = {
              content = content,
              reasoning = next(reasoning) and reasoning or nil,
              role = self.roles.llm,
            },
          }
        end

        local ok, json = pcall(vim.json.decode, adapter_utils.clean_streamed_data(data), { luanil = { object = true } })
        if not ok or type(json) ~= "table" then
          return nil
        end

        local step_types = self.temp.step_types or {}
        self.temp.step_types = step_types

        if json.event_type == "step.start" and json.step then
          step_types[json.index] = json.step.type

          if json.step.type == "thought" then
            local summary = join_text_blocks(json.step.summary)
            local signature = non_empty(json.step.signature)
            if not summary and not signature then
              return nil
            end
            return {
              status = "success",
              output = { role = self.roles.llm, reasoning = { content = summary, signature = signature } },
            }
          elseif json.step.type == "model_output" then
            local content = join_text_blocks(json.step.content)
            if not content then
              return nil
            end
            return { status = "success", output = { role = self.roles.llm, content = content } }
          elseif json.step.type == "function_call" and tools then
            -- The `arguments` field is only ever a placeholder (typically `{}`) at
            -- step.start; the real arguments arrive as a JSON-encoded string via a
            -- later `arguments_delta` step.delta event
            local initial_args = type(json.step.arguments) == "table"
                and next(json.step.arguments)
                and vim.json.encode(json.step.arguments)
              or nil

            table.insert(tools, {
              _index = json.index,
              id = json.step.id,
              name = json.step.name,
              args = initial_args,
              signature = json.step.signature,
            })
          end
          return nil
        end

        if json.event_type == "step.delta" and json.delta then
          local step_type = step_types[json.index]

          if json.delta.type == "thought_signature" then
            local signature = non_empty(json.delta.signature)
            if not signature then
              return nil
            end
            return {
              status = "success",
              output = { role = self.roles.llm, reasoning = { signature = signature } },
            }
          elseif json.delta.type == "thought_summary" then
            local text = json.delta.content and json.delta.content.text
            if not text then
              return nil
            end
            return { status = "success", output = { role = self.roles.llm, reasoning = { content = text } } }
          elseif json.delta.type == "text" then
            if step_type == "thought" then
              return {
                status = "success",
                output = { role = self.roles.llm, reasoning = { content = json.delta.text } },
              }
            end
            return { status = "success", output = { role = self.roles.llm, content = json.delta.text } }
          elseif json.delta.type == "arguments_delta" and tools then
            for _, tool in ipairs(tools) do
              if tool._index == json.index then
                tool.args = (tool.args or "") .. (json.delta.arguments or "")
                break
              end
            end
          end
          return nil
        end

        return nil
      end,
    },

    tools = {
      format_calls = function(self, args)
        local formatted = {}
        for _, tool in ipairs(args.tools) do
          local arguments
          if type(tool.args) == "table" then
            arguments = next(tool.args) and vim.json.encode(tool.args) or "{}"
          else
            arguments = tool.args and tool.args ~= "" and fix_concatenated_args(tool.args) or "{}"
          end

          local signature = non_empty(tool.signature)
          table.insert(formatted, {
            _index = tool._index,
            id = tool.id or string.format("call_%s_%d", os.time(), tool._index),
            -- Gemini 3 rejects a tool round whose calls come back without their signature
            _data = signature and { format = FORMAT, signature = signature } or nil,
            type = "function",
            ["function"] = {
              arguments = arguments,
              name = tool.name,
            },
          })
        end
        return formatted
      end,
    },
  },
}
