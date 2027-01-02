local ChatLocator = require("vibing.application.chat.chat_locator")
local Notify = require("vibing.core.utils.notify")
local Schedule = require("vibing.domain.project.schedule")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")

local M = {}

M.REPORTABLE = { done = true, failed = true, blocked = true }

---@param project Vibing.Project
---@param text string
---@param wake boolean
function M.tell_coordinator(project, text, wake)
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
  M.tell_coordinator(project, notice(project, settled, needs_coordinator), needs_coordinator)
  return project
end

---@param name string
---@param worker_bufnr number
function M.retire_watchdog(name, worker_bufnr)
  local coordinator = ChatLocator.resolve_all({ Store.load(name).coordinator })[1].bufnr
  if coordinator then
    require("vibing.application.chat.completion_notifier").on_sent(worker_bufnr, coordinator, "Report")
  end
end

---@param name string
---@param task_id string
---@param already_known boolean
function M.mark_stalled(name, task_id, already_known)
  local stalled
  local project = Store.update(name, function(project)
    stalled = TaskPlan.by_id(project.tasks)[task_id]
    stalled.stalled = true
  end)
  if already_known then
    return
  end
  M.tell_coordinator(
    project,
    string.format(
      "Project `%s`: the worker of task `%s` (%s) stopped without calling nvim_project_report. Read the end of %s "
        .. "and either send it back to work or, if it is waiting for background work of its own, leave it.",
      name,
      task_id,
      stalled.title,
      stalled.chat or "its chat"
    ),
    true
  )
end

return M
