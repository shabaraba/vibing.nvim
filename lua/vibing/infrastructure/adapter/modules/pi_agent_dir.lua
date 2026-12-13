--- @module vibing.infrastructure.adapter.modules.pi_agent_dir

local Notify = require("vibing.core.utils.notify")

local M = {}

local DEFAULT_DIR = "~/.pi/agent"
local ENV_VAR = "PI_CODING_AGENT_DIR"

--- @param value string|nil
--- @return string|nil
local function nonempty(value)
  if type(value) == "string" and value ~= "" then
    return value
  end
  return nil
end

--- @param path string
--- @return string
local function absolute(path)
  local resolved = vim.fn.fnamemodify(vim.fn.expand(path), ":p")
  return (resolved:gsub("/$", ""))
end

--- @class Vibing.PiAgentDir
--- @field dir string
--- @field from_setting boolean

--- @param config Vibing.Config|nil
--- @return Vibing.PiAgentDir
function M.resolve(config)
  local configured = nonempty(vim.tbl_get(config or {}, "ai", "agents", "pi", "extensions", "agent_dir"))
  if configured then
    return { dir = absolute(configured), from_setting = true }
  end
  local from_env = nonempty(vim.env[ENV_VAR])
  if from_env then
    return { dir = absolute(from_env), from_setting = false }
  end
  return { dir = absolute(DEFAULT_DIR), from_setting = false }
end

--- @param env table<string, string>
--- @param config Vibing.Config|nil
function M.apply_env(env, config)
  local resolved = M.resolve(config)
  if not resolved.from_setting then
    return
  end
  env[ENV_VAR] = resolved.dir
  if vim.fn.isdirectory(resolved.dir) == 0 then
    Notify.warn_once(
      "pi_agent_dir_missing:" .. resolved.dir,
      string.format(
        "ai.agents.pi.extensions.agent_dir does not exist: %s. Pi will start with it anyway.",
        resolved.dir
      )
    )
  end
end

return M
