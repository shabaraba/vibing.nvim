local Fs = require("vibing.core.utils.fs")

describe("SessionToken.install ownership", function()
  local SessionToken = require("vibing.infrastructure.rpc.session_token")
  local CommDir = require("vibing.infrastructure.rpc.comm_dir")
  local root
  local dir
  local saved_env

  local function read(name)
    local lines = vim.fn.readfile(dir .. "/" .. name)
    return lines[1]
  end

  before_each(function()
    root = vim.fn.tempname()
    Fs.ensure_dir(root)
    dir = root .. "/comm"
    saved_env = vim.env[CommDir.ENV_VAR]
    vim.env[CommDir.ENV_VAR] = nil
  end)

  after_each(function()
    vim.env[CommDir.ENV_VAR] = saved_env
    pcall(vim.fn.delete, root, "rf")
  end)

  it("records this pid as the owner and writes the token", function()
    local ok = SessionToken.install(dir, "tok-a")

    assert.is_true(ok)
    assert.equals("tok-a", read(CommDir.TOKEN_NAME))
    assert.equals(tostring(vim.fn.getpid()), read(CommDir.OWNER_NAME))
    local st = vim.loop.fs_lstat(dir .. "/" .. CommDir.OWNER_NAME)
    assert.equals(tonumber("0600", 8), st.mode % 4096)
  end)

  it("refuses to overwrite the token of an override directory owned by another live pid", function()
    Fs.ensure_dir(dir)
    vim.env[CommDir.ENV_VAR] = dir
    vim.fn.writefile({ tostring(vim.loop.os_getppid()) }, dir .. "/" .. CommDir.OWNER_NAME)
    vim.fn.writefile({ "parent-token" }, dir .. "/" .. CommDir.TOKEN_NAME)

    local ok, err = SessionToken.install(dir, "child-token")

    assert.is_false(ok)
    assert.is_truthy(err)
    assert.equals("parent-token", read(CommDir.TOKEN_NAME))
  end)

  it("overwrites a port-derived directory whose recorded pid is alive but unrelated", function()
    Fs.ensure_dir(dir)
    local reused = vim.loop.os_getppid()
    vim.fn.writefile({ tostring(reused) }, dir .. "/" .. CommDir.OWNER_NAME)
    vim.fn.writefile({ "stale-token" }, dir .. "/" .. CommDir.TOKEN_NAME)

    assert.is_true(SessionToken.install(dir, "fresh-token"))
    assert.equals("fresh-token", read(CommDir.TOKEN_NAME))
    assert.equals(tostring(vim.fn.getpid()), read(CommDir.OWNER_NAME))
  end)

  it("takes over a directory whose owner is dead", function()
    local proc = vim.system({ "true" })
    proc:wait()
    Fs.ensure_dir(dir)
    vim.fn.writefile({ tostring(proc.pid) }, dir .. "/" .. CommDir.OWNER_NAME)
    vim.fn.writefile({ "old" }, dir .. "/" .. CommDir.TOKEN_NAME)

    assert.is_true(SessionToken.install(dir, "new"))
    assert.equals("new", read(CommDir.TOKEN_NAME))
    assert.equals(tostring(vim.fn.getpid()), read(CommDir.OWNER_NAME))
  end)

  it("takes over a legacy directory with no owner file", function()
    Fs.ensure_dir(dir)
    vim.fn.writefile({ "old" }, dir .. "/" .. CommDir.TOKEN_NAME)

    assert.is_true(SessionToken.install(dir, "new"))
    assert.equals("new", read(CommDir.TOKEN_NAME))
  end)
end)
