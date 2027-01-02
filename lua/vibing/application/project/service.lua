local Brief = require("vibing.application.project.brief")
local ChatLocator = require("vibing.application.chat.chat_locator")
local Dispatcher = require("vibing.application.project.dispatcher")
local Schedule = require("vibing.domain.project.schedule")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")

local M = {}

---@param name string
---@param coordinator string
---@return Vibing.Project
function M.set_coordinator(name, coordinator)
  return Store.update(name, function(project)
    project.coordinator = coordinator
  end)
end

---@param name string
---@param additions table[]
---@param cancellations string[]
---@return Vibing.Project
function M.plan(name, additions, cancellations)
  local cancelled
  local project = Store.update(name, function(project)
    cancelled = Schedule.cancel(project.tasks, cancellations)
    project.tasks = TaskPlan.extend(project.tasks, additions)
  end)
  vim.schedule(function()
    M.stop_workers(cancelled)
    Dispatcher.dispatch(name)
  end)
  return project
end

---@param tasks Vibing.Project.Task[]
function M.stop_workers(tasks)
  for _, task in ipairs(tasks) do
    local bufnr = task.chat and ChatLocator.resolve_all({ task.chat })[1].bufnr
    local chat_buf = bufnr and require("vibing.presentation.chat.view").get_chat_buffer(bufnr)
    if chat_buf then
      require("vibing.application.chat.completion_notifier").forget(bufnr)
      chat_buf:cancel_turn()
    end
  end
end

---@param name string
---@param state "active"|"paused"
---@return Vibing.Project
function M.set_state(name, state)
  local project = Store.update(name, function(project)
    project.state = state
  end)
  if state == "active" then
    Dispatcher.requeue_interrupted_starts(name)
    Dispatcher.dispatch(name)
  end
  return project
end

---@param name string
---@return table
function M.status(name)
  local project = Store.load(name)
  local tasks = {}
  for _, task in ipairs(project.tasks) do
    table.insert(tasks, {
      id = task.id,
      title = task.title,
      status = task.status,
      stalled = task.stalled,
      depends_on = task.depends_on,
      repo = task.repo,
      workspace = task.workspace,
      chat = task.chat,
      summary = task.summary,
    })
  end
  local shared = Brief.shared_context(project)
  return {
    name = name,
    goal = project.goal,
    state = project.state,
    tasks = tasks,
    instructions = shared.instructions,
    memory_index = shared.memory,
    paths = Store.paths(name),
  }
end

return M
