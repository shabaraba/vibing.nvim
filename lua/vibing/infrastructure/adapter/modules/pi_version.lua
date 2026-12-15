--- @module vibing.infrastructure.adapter.modules.pi_version

local M = {}

M.MINIMUM = { 1, 2, 0 }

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
--- @return string
function M.format(version)
  return table.concat(version, ".")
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
--- @return string|nil
local function binary_path(config)
  local Descriptor = require("vibing.infrastructure.adapter.backends.pi")
  local RequestBuilder = require("vibing.infrastructure.adapter.modules.request_builder")
  local ok, binary = pcall(RequestBuilder.binary_path, Descriptor.request, "pi", config)
  if ok and type(binary) == "string" then
    return binary
  end
  return nil
end

--- @param config Vibing.Config
--- @return number[]|nil version, nil when the binary cannot be found or run
function M.get(config)
  local binary = binary_path(config)
  if not binary then
    return nil
  end
  if cache[binary] == nil then
    cache[binary] = measure(binary) or false
  end
  return cache[binary] or nil
end

--- @param config Vibing.Config
function M.invalidate(config)
  local binary = binary_path(config)
  if binary then
    cache[binary] = nil
  end
end

--- @param config Vibing.Config
--- @return boolean
function M.supports_mcp(config)
  local version = M.get(config)
  return version == nil or M.at_least(version, M.MINIMUM)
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
