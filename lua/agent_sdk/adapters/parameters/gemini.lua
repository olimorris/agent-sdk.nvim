--=============================================================================
-- Gemini - parameters become the Interactions API's request body
-- Ref: https://aistudio.google.com/api-reference/interactions-api/create-interaction
--=============================================================================

---@type table<string, agent_sdk.adapters.parameters.Mapping>
return {
  mode = {
    ref = "https://aistudio.google.com/api-reference/interactions-api/create-interaction",
    to = false,
  },
  model = {
    ref = "https://aistudio.google.com/api-reference/interactions-api/create-interaction",
    to = "model",
  },
  thought_level = {
    needs = "can_reason",
    omit = { "default" },
    ref = "https://aistudio.google.com/docs/thinking",
    to = "generation_config.thinking_level",
  },
}
