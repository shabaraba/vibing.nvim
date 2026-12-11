--- `--skill <dir>` for the skills a Pi run should know about.
---
--- Pi lists a skill's name and description in its own prompt and reads `SKILL.md` on demand, so
--- nothing here has to describe them. Two sources: the `skills/` directory of every resolved
--- vibing plugin, and the directories in `ai.agents.pi.extensions.skills` (for example
--- `~/.claude/skills`, which Pi does not read by itself and which is off by default because each
--- skill's description costs prompt tokens).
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
