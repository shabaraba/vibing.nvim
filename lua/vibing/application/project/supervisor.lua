local ChatLocator = require("vibing.application.chat.chat_locator")
local Dispatcher = require("vibing.application.project.dispatcher")
local ProjectRoot = require("vibing.application.project.project_root")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")
local TaskReport = require("vibing.application.project.task_report")
local Workers = require("vibing.application.project.workers")

local M = {}

local UNFINISHED = { running = true, blocked = true, failed = true }

---@param bufnr number
---@return string? project_name
---@return string? task_id
---@return Vibing.ChatBuffer? chat_buf
function M.membership(bufnr)
  local chat_buf = require("vibing.presentation.chat.view").get_chat_buffer(bufnr)
  if not chat_buf then
    return nil
  end
  local frontmatter = chat_buf:parse_frontmatter()
  return frontmatter.project, frontmatter.project_task, chat_buf
end

---@param project Vibing.Project
---@param bufnr number
---@return boolean
local function notifier_will_tell(project, bufnr)
  local coordinator = ChatLocator.resolve_all({ project.coordinator })[1]
  return coordinator ~= nil
    and coordinator.bufnr ~= nil
    and require("vibing.application.chat.completion_notifier").will_notify(bufnr, coordinator.bufnr)
end

---@param name string
---@param task_id string
---@param bufnr number
---@param chat_buf Vibing.ChatBuffer
local function check_stop(name, task_id, bufnr, chat_buf)
  local just_reported = TaskReport.take_reported(bufnr)
  local project = Store.load(name)
  local task = TaskPlan.by_id(project.tasks)[task_id]
  if just_reported or not task or not UNFINISHED[task.status] or not Workers.has_stopped(bufnr) then
    return
  end
  TaskReport.mark_stalled(name, { task })
  if not chat_buf:was_cancelled() and not notifier_will_tell(project, bufnr) then
    TaskReport.tell_stalled(project, { task })
  end
end

---@param name string
local function report_lost_workers(name)
  local project = Store.load(name)
  local open = Workers.open_chats(project.tasks)
  local lost = vim.tbl_filter(function(task)
    return task.status == "running" and task.chat and not task.stalled and Workers.has_stopped(open[task.id])
  end, project.tasks)
  if #lost > 0 then
    TaskReport.mark_stalled(name, lost)
    TaskReport.tell_stalled(project, lost)
  end
end

---@param name string
function M.resume(name)
  if Store.load(name).state ~= "active" then
    return
  end
  report_lost_workers(name)
  Dispatcher.resume(name)
end

---@param bufnr number
function M.on_response_done(bufnr)
  local name, task_id, chat_buf = M.membership(bufnr)
  if not name then
    return
  end
  ProjectRoot.run(name, function()
    if not Store.exists(name) then
      return
    end
    TaskReport.clear_resumed(name)
    if task_id then
      check_stop(name, task_id, bufnr, chat_buf)
    end
    Dispatcher.dispatch(name)
  end)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("VibingProjectSupervisor", { clear = true })
  require("vibing.core.events").on_response_done(group, "project supervisor", M.on_response_done)
end

return M
