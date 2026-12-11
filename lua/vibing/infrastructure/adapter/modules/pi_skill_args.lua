--- @module vibing.infrastructure.adapter.modules.pi_skill_args

local PluginDirs = require("vibing.infrastructure.plugins.plugin_dirs")

local M = {}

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
