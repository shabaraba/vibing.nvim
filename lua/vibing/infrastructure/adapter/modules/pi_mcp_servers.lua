--- The MCP servers a Pi run is handed, and whether the bundled one is among them.
---
--- Pi 1.2.0+ has its own MCP client, configured in `mcp.json`. vibing.nvim does not write that
--- file: the extension registers these servers for the session with `pi.registerMcpServer`, so the
--- user's configuration is never touched. The list travels in `VIBING_PI_MCP_SERVERS`.
--- @module vibing.infrastructure.adapter.modules.pi_mcp_servers

local PluginDirs = require("vibing.infrastructure.plugins.plugin_dirs")
local PluginContents = require("vibing.infrastructure.plugins.plugin_contents")
local PiVersion = require("vibing.infrastructure.adapter.modules.pi_version")

local M = {}

--- @param opts Vibing.AdapterOpts|nil
--- @param config Vibing.Config
--- @return boolean
function M.enabled(opts, config)
  if opts and opts.lightweight then
    return false
  end
  if vim.tbl_get(config or {}, "ai", "agents", "pi", "mcp", "enabled") == false then
    return false
  end
  return PiVersion.supports_mcp(config)
end

--- @class Vibing.PiMcpResolution
--- @field servers table<string, table> name to `{command, args, env}` or `{url}`
--- @field self_server string|nil registered name of the bundled server

--- Deduplicated first-plugin-wins, the precedence `--plugin-dir` gives the other backends.
--- `self_server` is matched by path, not name, so a project plugin cannot pose as the bundled one.
--- @param opts Vibing.AdapterOpts|nil
--- @param config Vibing.Config
--- @return Vibing.PiMcpResolution
function M.resolve(opts, config)
  local resolution = { servers = {} }
  if not M.enabled(opts, config) then
    return resolution
  end

  local self_dir = PluginDirs.self_plugin_dir()
  for _, dir in ipairs(PluginDirs.resolve(opts and opts.cwd, config)) do
    for _, server in ipairs(PluginContents.mcp_servers(dir)) do
      if not resolution.servers[server.name] then
        resolution.servers[server.name] = server.command
            and { command = server.command, args = server.args or {}, env = server.env or {} }
          or { url = server.url }
        if dir == self_dir and not resolution.self_server then
          resolution.self_server = server.name
        end
      end
    end
  end
  return resolution
end

--- @param opts Vibing.AdapterOpts|nil
--- @param config Vibing.Config
--- @return boolean
function M.bundled_reachable(opts, config)
  return M.resolve(opts, config).self_server ~= nil
end

return M
