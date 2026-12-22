--- @module vibing.infrastructure.adapter.modules.opencode_native_approval

local Process = require("vibing.infrastructure.adapter.modules.duplex_process")

local M = {}

local METHOD = "session/request_permission"

--- @param method string|nil
--- @return boolean
function M.handles(method)
  return method == METHOD
end

--- @param params table
--- @param kind string
--- @return string|nil option_id
local function option_for(params, kind)
  for _, option in ipairs(params.options or {}) do
    if option.kind == kind then
      return option.optionId
    end
  end
  return nil
end

--- @param record Vibing.DuplexProcess
--- @param msg table
--- @return boolean answered
--- @return string|nil notice
function M.handle(record, msg)
  local params = msg.params or {}
  local bridge = record._rpc and record._rpc.hook_installed == true
  local allow = bridge and option_for(params, "allow_once") or nil
  if allow then
    local answered = Process.write(record, {
      jsonrpc = "2.0",
      id = msg.id,
      result = { outcome = { outcome = "selected", optionId = allow } },
    })
    return answered, nil
  end

  local reject = option_for(params, "reject_once")
  local outcome = reject and { outcome = "selected", optionId = reject } or { outcome = "cancelled" }
  local answered = Process.write(record, { jsonrpc = "2.0", id = msg.id, result = { outcome = outcome } })
  if not answered then
    return false, nil
  end
  local tool = (params.toolCall or {}).title or "a tool call"
  local reason = bridge and " and offered no single-use approval, so vibing.nvim refused it."
    or "; this turn installed no vibing.nvim permission bridge, so it was refused."
  return true, "OpenCode asked for permission to run " .. tool .. reason
end

return M
