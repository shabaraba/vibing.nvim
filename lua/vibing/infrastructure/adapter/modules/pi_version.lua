--- Which Pi release is on this machine, measured once per binary with `pi --version`.
---
--- The flags this backend sends differ by release: `--no-mcp` exists from Pi 1.2.0 and is an
--- `Unknown option` error on 0.87.1 (measured), which fails the whole run rather than ignoring it.
--- A run whose version cannot be measured is treated as current, the release the backend targets.
--- @module vibing.infrastructure.adapter.modules.pi_version

local M = {}

--- Pi's built-in MCP client, `--no-mcp` and `pi.registerMcpServer` all arrive together.
M.MCP_MINIMUM = { 1, 2, 0 }

--- @type table<string, number[]|false>
local cache = {}

--- @param text string|nil
--- @return number[]|nil
function M.parse(text)
  local major, minor, patch = tostring(text or ""):match("(%d+)%.(%d+)%.(%d+)")
  if not major then
    return nil
  end
  return { tonumber(major), tonumber(minor), tonumber(patch) }
end

--- @param version number[]
--- @param minimum number[]
--- @return boolean
function M.at_least(version, minimum)
  for index = 1, 3 do
    if version[index] ~= minimum[index] then
      return version[index] > minimum[index]
    end
  end
  return true
end

--- @param binary string
--- @return number[]|nil
local function measure(binary)
  local ok, output = pcall(vim.fn.system, { binary, "--version" })
  if not ok or vim.v.shell_error ~= 0 then
    return nil
  end
  return M.parse(output)
end

--- @param config Vibing.Config
--- @return number[]|nil version, nil when the binary cannot be found or run
function M.get(config)
  local Descriptor = require("vibing.infrastructure.adapter.backends.pi")
  local RequestBuilder = require("vibing.infrastructure.adapter.modules.request_builder")
  local ok, binary = pcall(RequestBuilder.binary_path, Descriptor.request, "pi", config)
  if not ok or type(binary) ~= "string" then
    return nil
  end
  if cache[binary] == nil then
    cache[binary] = measure(binary) or false
  end
  return cache[binary] or nil
end

--- @param config Vibing.Config
--- @return boolean
function M.supports_mcp(config)
  local version = M.get(config)
  return version == nil or M.at_least(version, M.MCP_MINIMUM)
end

--- @param binary string
--- @param version number[]|nil
function M._set(binary, version)
  cache[binary] = version or false
end

function M._reset()
  cache = {}
end

return M
