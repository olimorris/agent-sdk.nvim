--=============================================================================
-- Copilot tokens - Ported from CodeCompanion's codecompanion/adapters/http/copilot/token.lua
--=============================================================================
local async = require("agent_sdk.utils.async")
local log = require("agent_sdk.log")

local M = {}

M.TOKEN_URL = "https://api.github.com/copilot_internal/v2/token"
M.NO_TOKEN = "No GitHub Copilot token was found. Sign in to Copilot with copilot.vim (https://github.com/github/copilot.vim) "
  .. "or copilot.lua (https://github.com/zbirenbaum/copilot.lua) first"

---@class agent_sdk.CopilotToken
---@field token string The token every request to Copilot sends
---@field expires_at number
---@field endpoints? { api?: string }

---The exchanged token, and the OAuth token it came from. Shared by every session
---@type { oauth: string|nil, token: agent_sdk.CopilotToken|nil }
M.cache = { oauth = nil, token = nil }

-- Only one exchange at a time: a second request waits and reuses the first one's token
local lock = vim.async.semaphore(1)

---Forget the exchanged token, e.g. after Copilot rejects it
function M.clear()
  M.cache = { oauth = nil, token = nil }
end

---Where copilot.vim and copilot.lua keep their sign-in
---@return string
local function config_dir()
  local xdg = os.getenv("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" and vim.fn.isdirectory(xdg) == 1 then
    return xdg
  end
  if vim.fn.has("win32") == 1 then
    return vim.fs.normalize("~/AppData/Local")
  end
  return vim.fs.normalize("~/.config")
end

---Find the GitHub OAuth token that copilot.vim or copilot.lua saved
---@async
---@return string|nil
local function oauth_token()
  local env = os.getenv("GITHUB_TOKEN")
  if env and env ~= "" and os.getenv("CODESPACES") then
    return env
  end

  local dir = vim.fs.joinpath(config_dir(), "github-copilot")

  -- 1. The JSON files
  for _, name in ipairs({ "hosts.json", "apps.json" }) do
    local path = vim.fs.joinpath(dir, name)
    if vim.uv.fs_stat(path) then
      local text = async.read_file(path)
      local ok, json = pcall(vim.json.decode, text or "")
      if ok and type(json) == "table" then
        for key, value in pairs(json) do
          if type(key) == "string" and key:find("github.com", 1, true) and type(value) == "table" then
            if type(value.oauth_token) == "string" and value.oauth_token ~= "" then
              return value.oauth_token
            end
          end
        end
      else
        log.warn("copilot: couldn't read", path)
      end
    end
  end

  -- 2. The SQLite database that newer versions of copilot.vim use
  local db = vim.fs.joinpath(dir, "auth.db")
  if vim.uv.fs_stat(db) then
    if vim.fn.executable("sqlite3") == 0 then
      log.warn("copilot: sqlite3 is needed to read the token from", db)
      return nil
    end
    local result = async.system({
      "sqlite3",
      db,
      "SELECT token_ciphertext FROM oauth_tokens WHERE auth_authority == 'github.com' LIMIT 1",
    }, { text = true })
    local token = result.code == 0 and vim.trim(result.stdout or "") or ""
    if token ~= "" then
      return token
    end
  end
end

---Swap the OAuth token for a Copilot token
---@async
---@param oauth string
---@return agent_sdk.CopilotToken|nil token, string|nil err
local function exchange(oauth)
  local client = require("agent_sdk.http").Client.new({
    adapter = {
      name = "copilot",
      env_replaced = {},
      headers = {
        Authorization = "Bearer " .. oauth,
        Accept = "application/json",
        ["User-Agent"] = "agent-sdk.nvim",
      },
    },
  })
  local response, err = client:get(M.TOKEN_URL)
  if not response then
    return nil, err
  end
  if type(response.status) ~= "number" or response.status < 200 or response.status >= 300 then
    return nil, ("%s error"):format(tostring(response.status))
  end
  local ok, json = pcall(vim.json.decode, response.body or "", { luanil = { object = true } })
  if not ok or type(json) ~= "table" or type(json.token) ~= "string" then
    return nil, "couldn't read the token response"
  end
  return json
end

---@param token agent_sdk.CopilotToken|nil
---@return boolean
local function fresh(token)
  return token ~= nil and type(token.expires_at) == "number" and token.expires_at > os.time()
end

---The Copilot token, exchanged again once it expires. Must run inside a vim.async task
---@async
---@return agent_sdk.CopilotToken|nil token, string|nil err
function M.get()
  local oauth = oauth_token()
  if not oauth then
    return nil, M.NO_TOKEN
  end

  return lock:with(function()
    local cache = M.cache
    if cache.oauth == oauth and fresh(cache.token) then
      return cache.token
    end

    log.debug("copilot: exchanging the GitHub token")
    local token, err = exchange(oauth)
    if not token then
      return nil, "couldn't authorize the GitHub Copilot token: " .. tostring(err)
    end
    M.cache = { oauth = oauth, token = token }
    return token
  end)
end

---The base URL that Copilot's requests go to
---@param token agent_sdk.CopilotToken
---@return string
function M.api_base(token)
  local api = token.endpoints and token.endpoints.api
  if type(api) ~= "string" or api == "" then
    api = "https://api.githubcopilot.com"
  end
  return (api:gsub("/+$", ""))
end

return M
