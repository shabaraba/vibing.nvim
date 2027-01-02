local M = {}

local MAX_ID_LENGTH = 40
local MAX_TITLE_LENGTH = 120
local SELECTION_KEYS = { "agent", "model", "effort", "profile" }

---@param value any
---@return any
local function present(value)
  if value == vim.NIL or value == "" then
    return nil
  end
  return value
end

---@param value any
---@param label string
---@return string
function M.require_slug(value, label)
  if type(value) ~= "string" or #value > MAX_ID_LENGTH or not value:match("^%a[%w_-]*$") then
    error(
      string.format(
        "%s must start with a letter and use at most %d letters, digits, '-' or '_', got %s",
        label,
        MAX_ID_LENGTH,
        vim.inspect(value)
      ),
      0
    )
  end
  return value
end

---@param value any
---@param label string
---@return string?
local function optional_line(value, label)
  value = present(value)
  if value == nil then
    return nil
  end
  if type(value) ~= "string" or value:find("%c") then
    error(label .. " must be a single-line string", 0)
  end
  return value
end

---@param input table
---@return Vibing.Project.Task
function M.normalize(input)
  if type(input) ~= "table" then
    error("Each task must be an object", 0)
  end
  local id = M.require_slug(input.id, "Task id")
  local label = "Task '" .. id .. "'"

  local title = optional_line(input.title, label .. " title")
  if not title or vim.fn.strchars(title) > MAX_TITLE_LENGTH then
    error(string.format("%s needs a title of at most %d characters", label, MAX_TITLE_LENGTH), 0)
  end
  if type(input.brief) ~= "string" or vim.trim(input.brief) == "" then
    error(label .. " needs a self-contained brief", 0)
  end

  local read_only = present(input.read_only) == true
  local workspace = present(input.workspace)
  if read_only and workspace then
    error(label .. " cannot be read_only and name a workspace; to read a workspace's changes, drop read_only", 0)
  end

  local base = optional_line(input.base, label .. " base")
  if read_only and base then
    error(label .. " cannot be read_only and name a base; it reads the tree as it is", 0)
  end
  if base and base:sub(1, 1) == "-" then
    error(label .. " base must name a git revision", 0)
  end

  local task = {
    id = id,
    title = title,
    brief = input.brief,
    depends_on = {},
    repo = optional_line(input.repo, label .. " repo") or ".",
    read_only = read_only,
    workspace = not read_only and M.require_slug(workspace or id, label .. " workspace"):lower() or nil,
    base = base,
    status = "pending",
  }
  for _, dependency in ipairs(present(input.depends_on) or {}) do
    table.insert(task.depends_on, M.require_slug(dependency, label .. " dependency"))
  end
  for _, key in ipairs(SELECTION_KEYS) do
    task[key] = optional_line(input[key], label .. " " .. key)
  end
  return task
end

return M
