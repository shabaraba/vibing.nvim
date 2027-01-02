local Dispatcher = require("vibing.application.project.dispatcher")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")
local TaskReport = require("vibing.application.project.task_report")

local M = {}

---@param bufnr number
---@return boolean
local function has_running_job(bufnr)
  return vim.iter(require("vibing.application.job.manager").list().jobs):any(function(job)
    return job.chat_bufnr == bufnr and job.status == "running"
  end)
end

---@return boolean
local function watchdog_reports_stops()
  return require("vibing.config").get().automation.orchestration.notifications.enabled
end

---@param bufnr number
---@param chat_buf Vibing.ChatBuffer
---@return boolean
local function stopped_silently(bufnr, chat_buf)
  return chat_buf:get_stop_reason() == nil
    and not chat_buf:is_parked_on_limit()
    and not chat_buf:is_responding()
    and not require("vibing.application.chat.message_queue").has_pending(bufnr)
    and not has_running_job(bufnr)
end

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

---@param bufnr number
function M.on_response_done(bufnr)
  local name, task_id, chat_buf = M.membership(bufnr)
  if not name or not task_id or not Store.exists(name) then
    return
  end
  local task = TaskPlan.by_id(Store.load(name).tasks)[task_id]
  if task and task.status == "running" and not task.stalled and stopped_silently(bufnr, chat_buf) then
    local already_known = chat_buf:was_cancelled() or watchdog_reports_stops()
    TaskReport.mark_stalled(name, task_id, already_known)
  end
  Dispatcher.dispatch(name)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("VibingProjectSupervisor", { clear = true })
  require("vibing.core.events").on_response_done(group, "project supervisor", M.on_response_done)
end

return M
