--=============================================================================
-- OpenAI Responses - parameters become the Responses API's request body
-- Ref: https://platform.openai.com/docs/api-reference/responses/create
--=============================================================================

---@type table<string, agent_sdk.adapters.parameters.Mapping>
return {
  mode = {
    ref = "https://platform.openai.com/docs/api-reference/responses/create",
    to = false,
  },
  model = {
    ref = "https://platform.openai.com/docs/api-reference/responses/create#responses-create-model",
    to = "model",
  },
  thought_level = {
    needs = "can_reason",
    omit = { "default" },
    ref = "https://platform.openai.com/docs/api-reference/responses/create#responses-create-reasoning-effort",
    to = "reasoning.effort",
  },
}
