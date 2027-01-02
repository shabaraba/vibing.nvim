local Brief = require("vibing.application.project.brief")
local CancelTree = require("vibing.application.chat.use_cases.cancel_tree")
local ChatLocator = require("vibing.application.chat.chat_locator")
local Dispatcher = require("vibing.application.project.dispatcher")
local Git = require("vibing.core.utils.git")
local GitSnapshot = require("vibing.core.utils.git_snapshot")
local ProjectRoot = require("vibing.application.project.project_root")
local Schedule = require("vibing.domain.project.schedule")
local Store = require("vibing.infrastructure.storage.project_store")
local Supervisor = require("vibing.application.project.supervisor")
local TaskPlan = require("vibing.domain.project.task_plan")

local M = {}

---@param tasks Vibing.Project.Task[]
local function stop_workers(tasks)
  local chats = vim.tbl_map(function(task)
    return task.chat or ""
  end, tasks)
  CancelTree.cancel_all(vim.tbl_filter(function(entry)
    return entry.bufnr ~= nil
  end, ChatLocator.resolve_all(chats)))
end

---@param repo string
---@return string
local function repository_of(repo)
  local dir = Git.resolve_working_dir(repo, Store.root())
  return dir and vim.fn.isdirectory(dir) == 1 and GitSnapshot.worktree_root(dir) or repo
end

---@param name string
---@param coordinator string
function M.set_coordinator(name, coordinator)
  Store.update(name, function(project)
    project.coordinator = coordinator
  end)
end

---@param name string
---@param additions table[]
---@param cancellations string[]
function M.plan(name, additions, cancellations)
  local cancelled
  Store.update(name, function(project)
    cancelled = Schedule.cancel(project.tasks, cancellations)
    project.tasks = TaskPlan.extend(project.tasks, additions, repository_of)
  end)
  vim.schedule(function()
    ProjectRoot.run(name, function()
      stop_workers(cancelled)
      Dispatcher.dispatch(name)
    end)
  end)
end

---@param name string
---@param state "active"|"paused"
function M.set_state(name, state)
  Store.update(name, function(project)
    project.state = state
  end)
  if state == "active" then
    Supervisor.resume(name)
  end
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
