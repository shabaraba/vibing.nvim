local ChatLocator = require("vibing.application.chat.chat_locator")
local MessageQueue = require("vibing.application.chat.message_queue")

local M = {}

---@param bufnr number?
---@return Vibing.ChatBuffer?
local function chat_buffer(bufnr)
  return bufnr and require("vibing.presentation.chat.view").get_chat_buffer(bufnr) or nil
end

---@param bufnr number
---@param chat_buf Vibing.ChatBuffer
---@return boolean
local function is_working(bufnr, chat_buf)
  return chat_buf:is_responding() or chat_buf:is_finishing_turn() or MessageQueue.has_pending(bufnr)
end

---@param bufnr number
---@return boolean
local function has_running_job(bufnr)
  return vim.iter(require("vibing.application.job.manager").list().jobs):any(function(job)
    return job.chat_bufnr == bufnr and job.status == "running"
  end)
end

---@param bufnr number?
---@return boolean
function M.has_stopped(bufnr)
  local chat_buf = chat_buffer(bufnr)
  if not chat_buf then
    return true
  end
  if is_working(bufnr, chat_buf) then
    return false
  end
  return chat_buf:get_stop_reason() ~= nil or not (chat_buf:is_parked_on_limit() or has_running_job(bufnr))
end

---@param tasks Vibing.Project.Task[]
---@return table<string, number>
function M.open_chats(tasks)
  local started = vim.tbl_filter(function(task)
    return task.chat ~= nil
  end, tasks)
  local entries = ChatLocator.resolve_all(vim.tbl_map(function(task)
    return task.chat
  end, started))
  local open = {}
  for position, task in ipairs(started) do
    open[task.id] = entries[position].bufnr
  end
  return open
end

---@param tasks Vibing.Project.Task[]
---@return table<string, boolean>
function M.working(tasks)
  local working = {}
  for id, bufnr in pairs(M.open_chats(tasks)) do
    local chat_buf = chat_buffer(bufnr)
    working[id] = chat_buf ~= nil and is_working(bufnr, chat_buf)
  end
  return working
end

return M
