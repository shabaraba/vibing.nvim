local Schedule = require("vibing.domain.project.schedule")
local Store = require("vibing.infrastructure.storage.project_store")

local M = {}

---@type table<string, string>
local root_of = {}

---@param path string
---@return string previous
local function change_dir(path)
  local ignored = vim.o.eventignore
  vim.o.eventignore = "DirChangedPre,DirChanged"
  local ok, previous = pcall(vim.fn.chdir, path)
  vim.o.eventignore = ignored
  if not ok or previous == "" then
    error("Could not enter " .. path, 0)
  end
  return previous
end

---@generic T
---@param name string
---@param act fun(): T
---@return T
function M.run(name, act)
  if not root_of[name] and Store.exists(name) then
    root_of[name] = Store.root()
  end
  local root = root_of[name]
  if not root or root == Store.root() then
    return act()
  end
  local previous = change_dir(root)
  local ok, result = pcall(act)
  change_dir(previous)
  if not ok then
    error(result, 0)
  end
  return result
end

---@param name string
---@return boolean
local function has_running_tasks(name)
  return M.run(name, function()
    return Store.exists(name) and Schedule.count(Store.load(name).tasks, "running") > 0
  end)
end

---@param name string
function M.enter(name)
  local here, known = Store.root(), root_of[name]
  if not known or known == here then
    return
  end
  if vim.startswith(here, known .. "/.vibing/worktrees/") then
    return
  end
  if vim.fn.isdirectory(known) == 1 and has_running_tasks(name) then
    error(string.format("Project '%s' of %s still has running tasks in this Neovim; use another name", name, known), 0)
  end
  root_of[name] = nil
end

return M
