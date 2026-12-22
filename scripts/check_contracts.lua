--=============================================================================
-- Checks that no contract in tests/contracts has been changed since the last release.
-- Run it with `make check_contracts`. The reasons are in ADR 0035
--=============================================================================
local DIR = "tests/contracts"

local errors = {}

---@param args string[]
---@return string[] lines
local function git(args)
  local result = vim.system(vim.list_extend({ "git" }, args), { text = true }):wait()
  if result.code ~= 0 then
    error(("git %s failed: %s"):format(table.concat(args, " "), result.stderr), 0)
  end
  return vim.split(vim.trim(result.stdout), "\n", { trimempty = true })
end

---Get the version a contract is for, from its file name
---@param path string
---@return string|nil
local function version_of(path)
  local major, minor = vim.fs.basename(path):match("^test_(%d+)_(%d+)%.lua$")
  return major and ("%s.%s"):format(major, minor)
end

---@return string|nil
local function last_release()
  local tags = vim.tbl_filter(function(tag)
    return tag:match("^v%d+%.%d+%.%d+$") ~= nil
  end, git({ "tag", "--list", "v*" }))
  table.sort(tags, vim.version.gt)
  return tags[1]
end

local oldest = dofile("lua/agentsdk/version.lua").oldest
local release = last_release()

if not vim.uv.fs_stat(("%s/test_%s.lua"):format(DIR, (oldest:gsub("%.", "_")))) then
  table.insert(errors, ("%s is the oldest supported version, but has no contract in %s"):format(oldest, DIR))
end

for _, path in ipairs(release and git({ "ls-tree", "-r", "--name-only", release, "--", DIR }) or {}) do
  local version = version_of(path)
  if version and not vim.uv.fs_stat(path) then
    if not vim.version.lt(version, oldest) then
      table.insert(errors, ("%s was removed, but %s is still supported"):format(path, version))
    end
  elseif version then
    -- Added lines are fine, as a promise can be written down late
    local stat = git({ "diff", "--numstat", release, "--", path })[1]
    if stat and stat:match("^%d+%s+(%d+)") ~= "0" then
      table.insert(errors, ("%s was changed since %s. Fix the SDK, not the contract"):format(path, release))
    end
  end
end

for _, message in ipairs(errors) do
  print("error: " .. message)
end
print(("%d errors, checked against %s"):format(#errors, release or "nothing, as there's no release yet"))
os.exit(#errors == 0 and 0 or 1)
