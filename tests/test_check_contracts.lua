local eq = MiniTest.expect.equality

local T = MiniTest.new_set()

local CONTRACT = "tests/contracts/test_0_1.lua"

---Release 0.1 in a new repo, make a change, then check the contracts
---@param change fun(write: fun(path: string, text: string), dir: string)
---@return { [1]: number, [2]: string } result The exit code and output
local function check(change)
  local dir = vim.fn.tempname()
  local function write(path, text)
    vim.fn.mkdir(vim.fs.dirname(vim.fs.joinpath(dir, path)), "p")
    vim.fn.writefile(vim.split(text, "\n"), vim.fs.joinpath(dir, path))
  end
  local function run(cmd)
    return vim.system(cmd, { cwd = dir, text = true }):wait()
  end
  write("lua/agentsdk/version.lua", 'return { current = "0.1.0", oldest = "0.1" }')
  write(CONTRACT, "one\ntwo")
  run({ "git", "init", "-q" })
  run({ "git", "add", "." })
  run({ "git", "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--no-gpg-sign", "-m", "release" })
  run({ "git", "-c", "tag.gpgSign=false", "tag", "v0.1.0" })
  change(write, dir)
  local script = vim.fn.fnamemodify("scripts/check_contracts.lua", ":p")
  local result = run({ vim.v.progpath, "--clean", "-l", script })
  return { result.code, result.stdout .. result.stderr }
end

local function fails(result, message)
  eq({ result[1], result[2]:find(message, 1, true) ~= nil }, { 1, true })
end

T["a released contract can gain tests, but not change"] = function()
  eq(check(function() end)[1], 0)
  eq(
    check(function(write)
      write(CONTRACT, "one\ntwo\nthree")
    end)[1],
    0
  )
  fails(
    check(function(write)
      write(CONTRACT, "one\nchanged")
    end),
    "Fix the SDK, not the contract"
  )
end

T["a contract can only be removed once its version isn't supported"] = function()
  local function remove(oldest)
    return check(function(write, dir)
      vim.fn.delete(vim.fs.joinpath(dir, CONTRACT))
      write("tests/contracts/test_0_2.lua", "one")
      write("lua/agentsdk/version.lua", ('return { current = "0.3.0", oldest = "%s" }'):format(oldest))
    end)
  end
  fails(remove("0.1"), "0.1 is still supported")
  eq(remove("0.2")[1], 0)
end

return T
