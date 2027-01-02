local TaskPlan = require("vibing.domain.project.task_plan")

local M = {}

local HOLDS_WORKSPACE = { running = true, blocked = true, failed = true }

---@param tasks Vibing.Project.Task[]
---@param status Vibing.Project.TaskStatus
---@return number
function M.count(tasks, status)
  local count = 0
  for _, task in ipairs(tasks) do
    if task.status == status then
      count = count + 1
    end
  end
  return count
end

---@param task Vibing.Project.Task
---@param index table<string, Vibing.Project.Task>
---@return boolean
local function dependencies_done(task, index)
  for _, id in ipairs(task.depends_on) do
    if index[id].status ~= "done" then
      return false
    end
  end
  return true
end

---@param tasks Vibing.Project.Task[]
---@param max_parallel number
---@param working table<string, boolean>? tasks whose chat is in the middle of a turn
---@return Vibing.Project.Task[]
function M.startable(tasks, max_parallel, working)
  working = working or {}
  local index = TaskPlan.by_id(tasks)
  local held = {}
  local free = max_parallel
  for _, task in ipairs(tasks) do
    if task.status == "running" or working[task.id] then
      free = free - 1
    end
    if task.workspace and (HOLDS_WORKSPACE[task.status] or working[task.id]) then
      held[task.workspace] = true
    end
  end

  local selected = {}
  for _, task in ipairs(tasks) do
    if #selected >= free then
      break
    end
    local available = not task.workspace or not held[task.workspace]
    if task.status == "pending" and available and dependencies_done(task, index) then
      table.insert(selected, task)
      if task.workspace then
        held[task.workspace] = true
      end
    end
  end
  return selected
end

---@param tasks Vibing.Project.Task[]
---@param ids string[]
---@return Vibing.Project.Task[]
function M.cancel(tasks, ids)
  local index = TaskPlan.by_id(tasks)
  local doomed = {}
  for _, id in ipairs(ids) do
    if not index[id] then
      error("Cannot cancel unknown task '" .. tostring(id) .. "'", 0)
    end
    doomed[id] = true
  end

  local function inherits_cancellation(task)
    return vim.iter(task.depends_on):any(function(id)
      return doomed[id] and index[id].status ~= "done"
    end)
  end
  local grew = true
  while grew do
    grew = false
    for _, task in ipairs(tasks) do
      if not doomed[task.id] and inherits_cancellation(task) then
        doomed[task.id] = true
        grew = true
      end
    end
  end

  local cancelled = {}
  for _, task in ipairs(tasks) do
    if doomed[task.id] and task.status ~= "done" and task.status ~= "cancelled" then
      table.insert(cancelled, task)
      task.status = "cancelled"
      task.stalled = nil
    end
  end
  return cancelled
end

---@param tasks Vibing.Project.Task[]
---@return boolean
function M.will_progress_alone(tasks)
  return M.count(tasks, "running") > 0 or #M.startable(tasks, 1) > 0
end

return M
