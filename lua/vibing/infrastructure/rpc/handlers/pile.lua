local M = {}

local GROUP_API = {
  "get_groups",
  "find_group",
  "create_group",
  "add_to_group",
  "remove_from_group",
  "set_group_order",
}

local function load_api(required)
  local ok, api = pcall(require, "pile")
  if not ok or type(api) ~= "table" then
    return nil, "pile.nvim is not installed"
  end
  for _, name in ipairs(required) do
    if type(api[name]) ~= "function" then
      return nil, "pile.nvim is too old: pile." .. name .. "() is missing"
    end
  end
  return api
end

local function require_api(required)
  local api, reason = load_api(required)
  if not api then
    error(reason)
  end
  return api
end

local function describe_buffer(buffer)
  return {
    bufnr = buffer.buf,
    path = buffer.path,
    display_name = buffer.display_name,
    alias = buffer.alias,
    modified = buffer.modified,
    git_status = buffer.git_status,
  }
end

-- A lookup for the colour pile shows for a window, resolved once so a caller with many windows
-- does not repeat a failed `require` per window. Returns nil when pile is absent or too old.
-- The lookup never raises and answers nil when pile has no colour to give: nvim_list_windows
-- must read the same with and without pile.
-- @return function|nil (winid) -> "#RRGGBB"|nil
function M.window_color_lookup()
  local api = load_api({ "get_window_color" })
  if not api then
    return nil
  end
  return function(winid)
    local ok, color = pcall(api.get_window_color, winid)
    if ok and type(color) == "string" then
      return color
    end
    return nil
  end
end

-- The sidebar's groups in the sidebar's order.
-- @return Table array of { tabnr, label, name, buffers }; the unassigned group has no tabnr.
-- @throws If pile.nvim is missing or too old.
function M.pile_groups(_params)
  local api = require_api({ "get_groups" })
  local groups = {}
  for _, group in ipairs(api.get_groups()) do
    local buffers = {}
    for _, buffer in ipairs(group.buffers or {}) do
      table.insert(buffers, describe_buffer(buffer))
    end
    table.insert(groups, {
      tabnr = group.tabnr,
      label = group.label,
      name = group.name,
      buffers = buffers,
    })
  end
  return { groups = groups }
end

local function resolve_paths(paths)
  if type(paths) ~= "table" or #paths == 0 then
    error("paths must be a non-empty array of file paths")
  end
  local resolved, seen = {}, {}
  for index, path in ipairs(paths) do
    if type(path) ~= "string" or path == "" then
      error(string.format("paths[%d] must be a non-empty string", index))
    end
    local full = vim.fn.fnamemodify(path, ":p")
    if vim.fn.filereadable(full) == 0 then
      error(string.format("paths[%d] does not exist: %s", index, path))
    end
    if not seen[full] then
      seen[full] = true
      table.insert(resolved, full)
    end
  end
  return resolved
end

local function buffers_of(api, tab)
  for _, group in ipairs(api.get_groups()) do
    if group.tab == tab then
      return group.buffers or {}
    end
  end
  return {}
end

local function check(ok, err)
  if not ok then
    error("pile refused the update: " .. tostring(err))
  end
end

local function sync_group(api, tab, paths)
  check(api.add_to_group(tab, paths))
  local bufs = vim.tbl_map(function(path)
    return vim.fn.bufadd(path)
  end, paths)
  local wanted = {}
  for _, buf in ipairs(bufs) do
    wanted[buf] = true
  end
  local stale = {}
  for _, buffer in ipairs(buffers_of(api, tab)) do
    if not wanted[buffer.buf] then
      table.insert(stale, buffer.buf)
    end
  end
  if #stale > 0 then
    check(api.remove_from_group(tab, stale))
  end
  check(api.set_group_order(tab, bufs))
end

-- Create the group called `name`, or make the existing one hold exactly `paths` in that order.
-- Focus stays where it is unless `focus` is true.
-- @param params.name string tab name (required)
-- @param params.paths table full or cwd-relative file paths (required, non-empty, must exist)
-- @param params.focus boolean move to the group's tab, whether created or updated (optional)
-- @return Table { success, created, name, count }
-- @throws If pile.nvim is missing or too old, an argument is invalid, or pile refuses.
function M.pile_set_group(params)
  local api = require_api(GROUP_API)
  local name = params and params.name
  if type(name) ~= "string" or name == "" then
    error("name must be a non-empty string")
  end
  local paths = resolve_paths(params.paths)

  local tab = api.find_group(name)
  if tab then
    sync_group(api, tab, paths)
    if params.focus == true and vim.api.nvim_tabpage_is_valid(tab) then
      vim.api.nvim_set_current_tabpage(tab)
    end
    return { success = true, created = false, name = name, count = #paths }
  end

  local created, err = api.create_group({ name = name, paths = paths, focus = params.focus == true })
  if not created then
    error("pile.create_group failed: " .. tostring(err))
  end
  return { success = true, created = true, name = name, count = #paths }
end

return M
