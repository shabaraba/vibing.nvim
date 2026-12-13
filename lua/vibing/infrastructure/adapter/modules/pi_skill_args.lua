--- @module vibing.infrastructure.adapter.modules.pi_skill_args

local PiAgentDir = require("vibing.infrastructure.adapter.modules.pi_agent_dir")
local PluginDirs = require("vibing.infrastructure.plugins.plugin_dirs")

local M = {}

--- The roots Pi discovers on its own (`pi.dev/docs/latest/skills`) plus the resolved config
--- directory, for the `/` menu.
--- @param config Vibing.Config
--- @return {path: string, source: "project"|"user"}[]
function M.completion_dirs(config)
  local dirs = {
    { path = ".pi/skills", source = "project" },
    { path = ".agents/skills", source = "project" },
    { path = PiAgentDir.resolve(config).dir .. "/skills", source = "user" },
    { path = "~/.agents/skills", source = "user" },
  }
  for _, configured in ipairs(vim.tbl_get(config, "ai", "agents", "pi", "extensions", "skills") or {}) do
    table.insert(dirs, { path = configured, source = "user" })
  end
  return dirs
end

--- @param ctx Vibing.RequestContext
--- @return string[]
function M.args(ctx)
  local directories = {}
  for _, plugin_dir in ipairs(PluginDirs.resolve(ctx.opts.cwd, ctx.config)) do
    table.insert(directories, plugin_dir .. "/skills")
  end
  for _, configured in ipairs(vim.tbl_get(ctx.config, "ai", "agents", "pi", "extensions", "skills") or {}) do
    table.insert(directories, vim.fn.expand(configured))
  end

  local args, seen = {}, {}
  for _, directory in ipairs(directories) do
    if not seen[directory] and vim.fn.isdirectory(directory) == 1 then
      seen[directory] = true
      table.insert(args, "--skill")
      table.insert(args, directory)
    end
  end
  return args
end

return M
