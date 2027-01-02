local M = {}

local GROUPS = { "Waiting on you", "Working", "Queued", "Done", "Cancelled" }

local GROUP_OF_STATUS = {
  pending = "Queued",
  running = "Working",
  blocked = "Waiting on you",
  failed = "Waiting on you",
  done = "Done",
  cancelled = "Cancelled",
}

local ATTENTION = {
  waiting_approval = "waiting for approval",
  asked_question = "asked a question",
  error = "last turn failed",
}

---@param task Vibing.Project.Task
---@param chat_status string?
---@return string group
---@return string? detail
local function classify(task, chat_status)
  if task.status == "running" then
    if ATTENTION[chat_status] then
      return "Waiting on you", ATTENTION[chat_status]
    end
    if task.stalled and chat_status ~= "responding" then
      return "Waiting on you", "stopped without a report"
    end
    if task.chat and not chat_status then
      return "Waiting on you", "chat is not open"
    end
  end
  if task.status == "blocked" or task.status == "failed" then
    if chat_status == "responding" then
      return "Working", "was " .. task.status
    end
    return GROUP_OF_STATUS[task.status], task.status
  end
  if task.status == "pending" and #task.depends_on > 0 then
    return "Queued", "after " .. table.concat(task.depends_on, ", ")
  end
  return GROUP_OF_STATUS[task.status], nil
end

---@param project Vibing.Project
---@param status_of fun(chat: string): string?
---@return string[] lines
---@return table<number, string> chat_at_line
function M.render(project, status_of)
  local grouped = {}
  for _, task in ipairs(project.tasks) do
    local group, detail = classify(task, task.chat and status_of(task.chat) or nil)
    grouped[group] = grouped[group] or {}
    table.insert(grouped[group], { task = task, detail = detail })
  end

  local lines = {
    string.format("# %s [%s]", project.name, project.state),
    "",
    "Goal: " .. project.goal:gsub("%s*\n%s*", " "),
  }
  local chat_at_line = {}
  for _, group in ipairs(GROUPS) do
    local entries = grouped[group]
    if entries then
      vim.list_extend(lines, { "", string.format("## %s (%d)", group, #entries) })
      for _, entry in ipairs(entries) do
        local detail = entry.detail and (" — " .. entry.detail) or ""
        table.insert(lines, string.format("- %s: %s%s", entry.task.id, entry.task.title, detail))
        chat_at_line[#lines] = entry.task.chat
      end
    end
  end
  if #project.tasks == 0 then
    vim.list_extend(lines, { "", "No tasks yet. Describe the work in the coordinator chat." })
  end
  return lines, chat_at_line
end

return M
