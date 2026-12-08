--- Resolves the directory the hook scripts and Neovim exchange request/response files through.
---
--- Single source of truth for what used to be a `/tmp/vibing-hook-<port>` string literal repeated
--- in permission.lua, rate_limit.lua and hook_cleanup.lua. `bin/hooks/*.sh` read the same
--- `$VIBING_HOOK_COMM_DIR` override, and the adapters spawn the CLI with `vim.fn.environ()`, so
--- both sides always agree.
---
--- @module vibing.infrastructure.rpc.comm_dir

local M = {}

M.ENV_VAR = "VIBING_HOOK_COMM_DIR"

--- Base directory containing every per-port comm directory.
M.ROOT = "/tmp"

--- Prefix of a comm directory's basename.
M.PREFIX = "vibing-hook-"

--- Basename of the session credential inside a comm directory (`rpc/session_token.lua`).
--- `bin/hooks/*.sh` and the MCP server read the same name.
M.TOKEN_NAME = "token"

--- Basename of the file naming the Neovim pid that owns a comm directory (`rpc/comm_owner.lua`).
--- Not read by `bin/hooks/*.sh` or the MCP server.
M.OWNER_NAME = "owner.pid"

--- Path of the comm directory a given RPC port would use.
--- @param port number|string
--- @return string
function M.for_port(port)
  return M.ROOT .. "/" .. M.PREFIX .. tostring(port)
end

--- True when `$VIBING_HOOK_COMM_DIR` names the directory, rather than this instance's port.
--- @return boolean
function M.is_overridden()
  local override = vim.env[M.ENV_VAR]
  return override ~= nil and override ~= ""
end

--- Path of the comm directory for this Neovim instance.
---
--- The key — the RPC port, or the pid when there is no port, so two portless instances cannot share
--- a directory — is `rpc/instance_key.lua`. It moved there when the generated hook settings needed
--- the same distinction for the same reason.
--- @return string
function M.path()
  if M.is_overridden() then
    return vim.env[M.ENV_VAR]
  end

  return M.for_port(require("vibing.infrastructure.rpc.instance_key").get())
end

return M
