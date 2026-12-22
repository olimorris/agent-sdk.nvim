local M = {}

---Build a permission handler that allows some kinds once and rejects the rest
---@param kinds string[] Tool kinds to allow, such as "read" and "search"
---@return fun(data: table)
function M.allow(kinds)
  local allowed = {}
  for _, kind in ipairs(kinds or {}) do
    allowed[kind] = true
  end

  return function(data)
    local wanted = allowed[data.tool_call and data.tool_call.kind] and "allow_once" or "reject_once"
    for _, option in ipairs(data.options or {}) do
      if option.kind == wanted then
        return data.respond(option.id)
      end
    end
    -- The agent offered no option of the needed kind, so cancel
    data.respond(nil)
  end
end

return M
