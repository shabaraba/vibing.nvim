--- Cleanup stale hook communication directories from previous sessions
--- @module vibing.infrastructure.adapter.modules.hook_cleanup

local M = {}

--- Comm directories owned by a Neovim that is still running.
--- `registry.list()` already drops entries whose PID is gone, so whatever it returns is live.
--- Note this only covers instances that have a port: an instance still on `CommDir.path()`'s
--- portless fallback is not in the registry. Nothing writes there (the hooks exit early without
--- `VIBING_NVIM_RPC_PORT`), so there is nothing to protect, but it is not a complete set.
--- @return table<string, boolean> set of directory paths
local function live_comm_dirs()
  local ok, dirs = pcall(function()
    local registry = require("vibing.infrastructure.rpc.registry")
    local CommDir = require("vibing.infrastructure.rpc.comm_dir")
    local result = {}
    for _, instance in ipairs(registry.list()) do
      if instance.port then
        result[CommDir.for_port(instance.port)] = true
      end
    end
    return result
  end)
  return ok and dirs or {}
end

--- A directory with no owner file was written by a version that did not record one, so only the
--- registry (blind to other `XDG_DATA_HOME`s) and its age can speak for it.
M.LEGACY_MIN_AGE_SEC = 7 * 24 * 60 * 60

--- @param dir string
--- @param registry_dirs fun(): table<string, boolean> registry-derived live directories, read lazily
--- @return boolean
local function is_stale(dir, registry_dirs)
  local CommOwner = require("vibing.infrastructure.rpc.comm_owner")
  local owner = CommOwner.read(dir)
  if owner then
    return not CommOwner.is_live(owner)
  end
  if registry_dirs()[dir] then
    return false
  end
  local stat = vim.loop.fs_stat(dir)
  return stat ~= nil and os.time() - stat.mtime.sec >= M.LEGACY_MIN_AGE_SEC
end

--- Remove stale /tmp/vibing-hook-* directories
--- Cleans up leftover .req/.res files from previous vibing.nvim sessions.
--- "Stale" means the owning Neovim is gone, judged by the pid the directory records
--- (`rpc/comm_owner.lua`): this instance's own directory is only swept of leftover files, and a
--- directory belonging to another *running* instance is left completely alone. Deleting those
--- would destroy in-flight hook requests and the token of a healthy concurrent session
--- (see handbook/architecture/cli-integration.md).
function M.cleanup_stale_dirs()
  local CommDir = require("vibing.infrastructure.rpc.comm_dir")
  local CommOwner = require("vibing.infrastructure.rpc.comm_owner")
  local current_dir = CommDir.path()

  -- Sweep our own directory up front: $VIBING_HOOK_COMM_DIR can put it outside ROOT, where the
  -- scan below would never reach it. Not when another running Neovim owns it (an inherited
  -- override): those are its in-flight requests.
  if not CommOwner.protected_owner(current_dir) then
    M._cleanup_files_in_dir(current_dir)
  end

  local handle = vim.loop.fs_scandir(CommDir.ROOT)
  if not handle then
    return
  end

  local prefix_pattern = "^" .. vim.pesc(CommDir.PREFIX)
  local in_use
  -- Only an ownerless directory needs the registry, so the usual startup never reads it.
  local function registry_dirs()
    in_use = in_use or live_comm_dirs()
    return in_use
  end

  while true do
    local name, type = vim.loop.fs_scandir_next(handle)
    if not name then
      break
    end
    if type == "directory" and name:match(prefix_pattern) then
      local dir = CommDir.ROOT .. "/" .. name
      if dir ~= current_dir then
        if is_stale(dir, registry_dirs) then
          M._remove_dir_recursive(dir)
        end
      end
    end
  end
end

--- Remove only .req and .res files inside a directory (keep dir alive)
--- @param dir string
function M._cleanup_files_in_dir(dir)
  local handle = vim.loop.fs_scandir(dir)
  if not handle then
    return
  end
  while true do
    local name = vim.loop.fs_scandir_next(handle)
    if not name then
      break
    end
    -- .fail is written by stop-failure.sh and consumed by the rate_limit handler; if that
    -- handler never ran (Neovim was already gone), the file would otherwise stay forever.
    -- `token` is not in this list: it is the live session credential (`comm_dir.TOKEN_NAME`),
    -- and deleting it here would make every later RPC call fail closed until Neovim restarts.
    if name:match("%.req$") or name:match("%.res$") or name:match("%.tmp$") or name:match("%.fail$") then
      os.remove(dir .. "/" .. name)
    end
  end
end

--- Remove a directory and all its contents
--- @param dir string
function M._remove_dir_recursive(dir)
  local handle = vim.loop.fs_scandir(dir)
  if not handle then
    return
  end
  while true do
    local name = vim.loop.fs_scandir_next(handle)
    if not name then
      break
    end
    os.remove(dir .. "/" .. name)
  end
  vim.loop.fs_rmdir(dir)
end

return M
