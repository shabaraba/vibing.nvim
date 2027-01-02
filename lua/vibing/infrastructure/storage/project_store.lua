local Events = require("vibing.core.events")
local Fs = require("vibing.core.utils.fs")
local Git = require("vibing.core.utils.git")
local TaskInput = require("vibing.domain.project.task_input")

---@class Vibing.Project
---@field name string
---@field goal string
---@field state "active"|"paused"
---@field coordinator string?
---@field tasks Vibing.Project.Task[]

local M = {}

---@return string
function M.root()
  return Git.get_root() or vim.fn.getcwd()
end

---@return string
local function projects_dir()
  return M.root() .. "/.vibing/projects"
end

---@param name string
---@return string
function M.dir(name)
  return projects_dir() .. "/" .. TaskInput.require_slug(name, "Project name")
end

---@param name string
---@return {instructions: string, memory: string, memory_index: string, files: string}
function M.paths(name)
  local dir = M.dir(name)
  return {
    instructions = dir .. "/instructions.md",
    memory = dir .. "/memory",
    memory_index = dir .. "/memory/MEMORY.md",
    files = dir .. "/files",
  }
end

---@param name string
---@return string
local function state_file(name)
  return M.dir(name) .. "/project.json"
end

---@param name string
---@return boolean
function M.exists(name)
  return vim.fn.filereadable(state_file(name)) == 1
end

---@param project Vibing.Project
function M.save(project)
  local target = state_file(project.name)
  local staged = string.format("%s.%d.tmp", target, vim.fn.getpid())
  if vim.fn.writefile({ vim.json.encode(project) }, staged) ~= 0 then
    error("Could not write " .. staged, 0)
  end
  local renamed, err = vim.uv.fs_rename(staged, target)
  if not renamed then
    error("Could not save project state: " .. tostring(err), 0)
  end
  Events.emit_project_changed(project.name)
end

---@param name string
---@return Vibing.Project
function M.load(name)
  if not M.exists(name) then
    error("No vibing project named '" .. name .. "'", 0)
  end
  local content = table.concat(vim.fn.readfile(state_file(name)), "\n")
  local ok, project = pcall(vim.json.decode, content, { luanil = { object = true, array = true } })
  if not ok or type(project) ~= "table" or type(project.tasks) ~= "table" then
    error("Project state is unreadable: " .. state_file(name), 0)
  end
  return project
end

---@param name string
---@param goal string
---@return Vibing.Project
function M.create(name, goal)
  if M.exists(name) then
    error("Project '" .. name .. "' already exists", 0)
  end
  local paths = M.paths(name)
  Fs.ensure_dir(paths.memory)
  Fs.ensure_dir(paths.files)
  for _, file in ipairs({ paths.instructions, paths.memory_index }) do
    if vim.fn.filereadable(file) == 0 then
      vim.fn.writefile({}, file)
    end
  end
  local project = { name = name, goal = goal, state = "active", tasks = {} }
  M.save(project)
  return project
end

---@return string[]
function M.names()
  local names = {}
  for _, file in ipairs(vim.fn.glob(projects_dir() .. "/*/project.json", false, true)) do
    table.insert(names, vim.fn.fnamemodify(file, ":h:t"))
  end
  table.sort(names)
  return names
end

---@param name string
---@param change fun(project: Vibing.Project)
---@return Vibing.Project
function M.update(name, change)
  local project = M.load(name)
  change(project)
  M.save(project)
  return project
end

---@param old_path string
---@param new_path string
function M.rename_chat(old_path, new_path)
  local root = Git.get_root() or false
  local old_abs = vim.fn.resolve(vim.fn.fnamemodify(old_path, ":p"))
  local new_display = Git.to_display_path(new_path, root)

  ---@param display_path string?
  ---@return boolean
  local function is_renamed(display_path)
    return display_path ~= nil and vim.fn.resolve(Git.from_display_path(display_path, root)) == old_abs
  end

  for _, name in ipairs(M.names()) do
    local project = M.load(name)
    local changed = is_renamed(project.coordinator)
    if changed then
      project.coordinator = new_display
    end
    for _, task in ipairs(project.tasks) do
      if is_renamed(task.chat) then
        task.chat = new_display
        changed = true
      end
    end
    if changed then
      M.save(project)
    end
  end
end

return M
