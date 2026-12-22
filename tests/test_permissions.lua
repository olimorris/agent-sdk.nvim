local agentsdk = require("agentsdk")
local sdk = agentsdk.use({ plugin = "tests" })
local test = require("agentsdk.test")

local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local all_options = {
  { id = "always", name = "Always allow", kind = "allow_always" },
  { id = "once", name = "Allow", kind = "allow_once" },
  { id = "never", name = "Always reject", kind = "reject_always" },
  { id = "no", name = "Reject", kind = "reject_once" },
}

-- Runs one turn in which the agent asks permission for each tool kind, and returns the responses
local function responses_for(kinds, options)
  local events = {}
  for _, kind in ipairs(kinds) do
    table.insert(events, { type = "permission_request", tool_call = { id = kind, kind = kind }, options = options })
  end
  table.insert(events, { type = "done" })

  local scripted = test.adapter({ type = "acp", replies = { events } })
  agentsdk.setup({ adapters = { scripted = scripted } })
  local session = sdk.session({
    adapter = sdk.adapter("scripted"),
    on = { request = { permission = sdk.permissions.allow({ "read", "search" }) } },
  })
  session:prompt({ content = "go" }):wait(1000)
  return scripted.responses
end

T["allows listed kinds once and rejects the rest once"] = function()
  eq(responses_for({ "read", "execute", "search", "edit" }, all_options), { "once", "no", "once", "no" })
end

T["cancels when the agent offers no option of the needed kind"] = function()
  local allow_only = { { id = "once", name = "Allow", kind = "allow_once" } }
  local reject_only = { { id = "no", name = "Reject", kind = "reject_once" } }
  eq(responses_for({ "edit" }, allow_only), { vim.NIL })
  eq(responses_for({ "read" }, reject_only), { vim.NIL })
end

return T
