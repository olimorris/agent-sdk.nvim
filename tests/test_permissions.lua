local permissions = require("agentsdk").use({ plugin = "tests" }).permissions

local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local all_options = {
  { id = "always", name = "Always allow", kind = "allow_always" },
  { id = "once", name = "Allow", kind = "allow_once" },
  { id = "never", name = "Always reject", kind = "reject_always" },
  { id = "no", name = "Reject", kind = "reject_once" },
}

---Ask a policy that allows read and search about one kind of tool call
local function responses_for(kind, options)
  local responses = {}
  permissions.allow({ "read", "search" })({
    options = options,
    respond = function(id)
      table.insert(responses, id or vim.NIL)
    end,
    tool_call = { kind = kind },
  })
  return responses
end

T["allows listed kinds once and rejects the rest once"] = function()
  eq(responses_for("read", all_options), { "once" })
  eq(responses_for("execute", all_options), { "no" })
  eq(responses_for("search", all_options), { "once" })
  eq(responses_for("edit", all_options), { "no" })
end

T["cancels when the agent offers no option of the needed kind"] = function()
  local allow_only = { { id = "once", name = "Allow", kind = "allow_once" } }
  local reject_only = { { id = "no", name = "Reject", kind = "reject_once" } }
  eq(responses_for("edit", allow_only), { vim.NIL })
  eq(responses_for("read", reject_only), { vim.NIL })
end

return T
