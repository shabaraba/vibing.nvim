--- Which Neovim a comm directory belongs to.
---
--- The registry that `hook_cleanup` consulted lives under `stdpath("data")`, so a Neovim started
--- with another `XDG_DATA_HOME` or `NVIM_APPNAME` could not see this one, and the directory (token
--- included) of a healthy instance looked like a leftover. The directory carries its owner's pid
--- instead, in a file every instance on the machine can read.
--- @module vibing.infrastructure.rpc.comm_owner

local uv = vim.loop
local CommDir = require("vibing.infrastructure.rpc.comm_dir")
local PrivateFile = require("vibing.infrastructure.rpc.private_file")

local M = {}

--- @param dir string
--- @return number|nil pid nil when the file is missing or does not hold a pid
function M.read(dir)
  local fd = uv.fs_open(dir .. "/" .. CommDir.OWNER_NAME, "r", 0)
  if not fd then
    return nil
  end
  local data = uv.fs_read(fd, 32, 0)
  uv.fs_close(fd)
  local pid = type(data) == "string" and tonumber(data:match("^%s*(%d+)%s*$")) or nil
  if pid and pid > 0 then
    return pid
  end
  return nil
end

--- A process this user cannot signal (EPERM) still exists.
--- @param pid number
--- @return boolean
function M.is_live(pid)
  local ok, _, name = uv.kill(pid, 0)
  return ok == 0 or name == "EPERM"
end

--- The pid of a running Neovim other than this one that owns `dir`.
--- @param dir string
--- @return number|nil
function M.foreign_live_owner(dir)
  local pid = M.read(dir)
  if pid and pid ~= vim.fn.getpid() and M.is_live(pid) then
    return pid
  end
  return nil
end

--- The running Neovim whose directory `dir` must be left alone, or nil.
---
--- Only an override can be shared with a live instance: a port-derived directory is ours as soon
--- as we bound the port, and its recorded owner is a dead Neovim whose pid was reused.
--- @param dir string
--- @return number|nil
function M.protected_owner(dir)
  if CommDir.is_overridden() then
    return M.foreign_live_owner(dir)
  end
  return nil
end

--- Record this Neovim as the owner of `dir`.
--- @param dir string
--- @return boolean ok
--- @return string|nil err
function M.write(dir)
  return PrivateFile.write(dir .. "/" .. CommDir.OWNER_NAME, tostring(vim.fn.getpid()))
end

return M
