local ChatLocator = require("vibing.application.chat.chat_locator")
local Notify = require("vibing.core.utils.notify")
local Schedule = require("vibing.domain.project.schedule")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")
local Workers = require("vibing.application.project.workers")

local M = {}

---@type table<number, boolean>
local reported = {}

M.REPORTABLE = { done = true, failed = true, blocked = true }

---@param project Vibing.Project
---@param text string
---@param wake boolean
local function tell_coordinator(project, text, wake)
  local ok, err = pcall(function()
    local bufnr = ChatLocator.open(project.coordinator)
    local queued, queue_err = require("vibing.application.chat.message_queue").enqueue_notice(bufnr, text, not wake)
    if not queued then
      error(queue_err, 0)
    end
    require("vibing.application.chat.completion_notifier").retry_delivery(bufnr)
  end)
  if not ok then
    Notify.warn(string.format("Could not reach the coordinator of %s: %s", project.name, tostring(err)), "Project")
  end
end

---@param tasks Vibing.Project.Task[]
---@return string
local function tally(tasks)
  local parts = {}
  for _, status in ipairs({ "done", "running", "pending", "blocked", "failed", "cancelled" }) do
    local count = Schedule.count(tasks, status)
    if count > 0 then
      table.insert(parts, count .. " " .. status)
    end
  end
  return table.concat(parts, ", ")
end

---@param project Vibing.Project
---@param task Vibing.Project.Task
---@param needs_coordinator boolean
---@return string
local function notice(project, task, needs_coordinator)
  local lines = {
    string.format("Project `%s`: task `%s` (%s) is %s.", project.name, task.id, task.title, task.status),
    "",
    task.summary or "",
    "",
    "Tasks: " .. tally(project.tasks) .. (task.chat and (". Chat: " .. task.chat) or "."),
  }
  if needs_coordinator then
    table.insert(lines, "")
    table.insert(
      lines,
      task.status == "done"
          and "Nothing is left that the harness can start by itself. Check the results against the goal."
        or "Tasks that depend on it, or share its workspace, wait until this is resolved."
    )
  end
  return table.concat(lines, "\n")
end

---@param name string
---@param task_id string
---@param status "done"|"failed"|"blocked"
---@param summary string
---@return Vibing.Project
function M.settle(name, task_id, status, summary)
  local settled
  local project = Store.update(name, function(project)
    settled = TaskPlan.by_id(project.tasks)[task_id]
    if not settled then
      error(string.format("Project '%s' has no task '%s'", name, task_id), 0)
    end
    if settled.status == "cancelled" then
      error(string.format("Task '%s' was cancelled; stop working on it", task_id), 0)
    end
    settled.status = status
    settled.summary = summary
    settled.stalled = nil
  end)

  local needs_coordinator = status ~= "done" or not Schedule.will_progress_alone(project.tasks)
  tell_coordinator(project, notice(project, settled, needs_coordinator), needs_coordinator)
  return project
end

---@param project Vibing.Project
---@param worker_bufnr number
local function retire_watchdog(project, worker_bufnr)
  local coordinator = ChatLocator.resolve_all({ project.coordinator })[1].bufnr
  if coordinator then
    require("vibing.application.chat.completion_notifier").on_sent(worker_bufnr, coordinator, "Report")
  end
end

---@param name string
---@param task_id string
---@param bufnr number
---@param status "done"|"failed"|"blocked"
---@param summary string
function M.receive(name, task_id, bufnr, status, summary)
  local project = M.settle(name, task_id, status, summary)
  reported[bufnr] = true
  retire_watchdog(project, bufnr)
end

---@param bufnr number
---@return boolean
function M.take_reported(bufnr)
  local was_reported = reported[bufnr] == true
  reported[bufnr] = nil
  return was_reported
end

---@param name string
---@param tasks Vibing.Project.Task[]
function M.mark_stalled(name, tasks)
  Store.update(name, function(project)
    local index = TaskPlan.by_id(project.tasks)
    for _, task in ipairs(tasks) do
      index[task.id].stalled = true
    end
  end)
end

---@param name string
function M.clear_resumed(name)
  local tasks = Store.load(name).tasks
  local working = Workers.working(tasks)
  local function has_resumed(task)
    return task.stalled and working[task.id]
  end
  if not vim.iter(tasks):any(has_resumed) then
    return
  end
  Store.update(name, function(project)
    for _, task in ipairs(vim.tbl_filter(has_resumed, project.tasks)) do
      task.stalled = nil
    end
  end)
end

---@param project Vibing.Project
---@param tasks Vibing.Project.Task[]
function M.tell_stalled(project, tasks)
  local lines = {
    string.format("Project `%s`: these workers stopped without calling nvim_project_report.", project.name),
    "",
  }
  for _, task in ipairs(tasks) do
    table.insert(lines, string.format("- `%s` (%s, %s): %s", task.id, task.title, task.status, task.chat))
  end
  vim.list_extend(lines, {
    "",
    "Read the end of each chat and send the worker back to work, or leave it if it waits for the user or for "
      .. "background work of its own.",
  })
  tell_coordinator(project, table.concat(lines, "\n"), true)
end

return M
