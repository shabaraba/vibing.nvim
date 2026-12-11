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

--- @param config Vibing.Config
--- @return string
function M.bundled_exposure(config)
  return vim.tbl_get(config or {}, "ai", "agents", "pi", "extensions", "mcp_exposure") or "direct"
end

--- @class Vibing.PiMcpResolution
--- @field servers table<string, table> name to `{command, args, env}` or `{url}`
--- @field self_server string|nil registered name of the bundled server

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
          resolution.servers[server.name].exposure = M.bundled_exposure(config)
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
