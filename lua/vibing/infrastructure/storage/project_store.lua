local Events = require("vibing.core.events")
local Fs = require("vibing.core.utils.fs")
local GitSnapshot = require("vibing.core.utils.git_snapshot")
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
  return GitSnapshot.worktree_root() or vim.fn.getcwd()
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
function M.state_files()
  return vim.fn.glob(projects_dir() .. "/*/project.json", false, true)
end

---@param file string
---@return string
function M.name_of(file)
  return vim.fn.fnamemodify(file, ":h:t")
end

---@return string[]
function M.names()
  local names = vim.tbl_map(M.name_of, M.state_files())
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

return M
