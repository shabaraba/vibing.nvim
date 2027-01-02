local Brief = require("vibing.application.project.brief")
local ChatLocator = require("vibing.application.chat.chat_locator")
local Git = require("vibing.core.utils.git")
local Schedule = require("vibing.domain.project.schedule")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")
local TaskReport = require("vibing.application.project.task_report")
local Workspace = require("vibing.application.project.workspace")

local M = {}

---@type table<string, boolean>
local starting = {}

---@param name string
---@param task_id string
---@return string
local function start_key(name, task_id)
  return name .. "/" .. task_id
end

---@return number
local function max_parallel()
  return require("vibing.config").get().automation.projects.max_parallel
end

---@param name string
---@param task_id string
---@param change fun(task: Vibing.Project.Task)
---@return Vibing.Project
---@return Vibing.Project.Task
local function update_task(name, task_id, change)
  local updated
  local project = Store.update(name, function(project)
    updated = TaskPlan.by_id(project.tasks)[task_id]
    change(updated)
  end)
  return project, updated
end

---@param name string
---@param task Vibing.Project.Task
---@param working_dir string
---@return number
local function create_worker(name, task, working_dir)
  local worker = require("vibing.infrastructure.rpc.handlers.chat").create_chat({
    position = "back",
    working_dir = working_dir,
    from_bufnr = ChatLocator.open(Store.load(name).coordinator),
    task = string.format("[%s] %s", task.id, task.title),
    agent = task.agent,
    model = task.model,
    effort = task.effort,
    profile = task.profile,
  })
  local chat_buf = require("vibing.presentation.chat.view").get_chat_buffer(worker.bufnr)
  chat_buf:update_frontmatter("project", name)
  chat_buf:update_frontmatter("project_task", task.id)
  require("vibing.presentation.chat.modules.file_manager").save_buffer(worker.bufnr)
  return worker.bufnr
end

---@param name string
---@param task_id string
---@param working_dir string
local function start_worker(name, task_id, working_dir)
  local task = TaskPlan.by_id(Store.load(name).tasks)[task_id]
  if task.status ~= "running" then
    return
  end
  local bufnr = create_worker(name, task, working_dir)
  local project, started = update_task(name, task_id, function(current)
    current.chat = Git.to_display_path(vim.api.nvim_buf_get_name(bufnr))
  end)
  require("vibing.infrastructure.rpc.handlers.message").send_message({
    bufnr = bufnr,
    message = Brief.compose(project, started, bufnr),
    queue_if_busy = true,
  })
end

---@param name string
---@param task Vibing.Project.Task
local function launch(name, task)
  Workspace.prepare(name, task, function(err, working_dir)
    starting[start_key(name, task.id)] = nil
    local ok, start_err = err == nil, err
    if ok then
      ok, start_err = pcall(start_worker, name, task.id, working_dir)
    end
    if not ok then
      TaskReport.settle(name, task.id, "failed", "The harness could not start this task: " .. tostring(start_err))
      M.dispatch(name)
    end
  end)
end

---@param name string
---@param selected Vibing.Project.Task[]
local function claim(name, selected)
  Store.update(name, function(project)
    local index = TaskPlan.by_id(project.tasks)
    for _, task in ipairs(selected) do
      index[task.id].status = "running"
      starting[start_key(name, task.id)] = true
    end
  end)
end

---@param name string
function M.dispatch(name)
  local project = Store.load(name)
  if project.state ~= "active" then
    return
  end
  local selected = Schedule.startable(project.tasks, max_parallel())
  if #selected == 0 then
    return
  end
  claim(name, selected)
  for _, task in ipairs(selected) do
    launch(name, task)
  end
end

---@param name string
function M.requeue_interrupted_starts(name)
  local function was_interrupted(task)
    return task.status == "running" and not task.chat and not starting[start_key(name, task.id)]
  end
  if not vim.iter(Store.load(name).tasks):any(was_interrupted) then
    return
  end
  Store.update(name, function(project)
    for _, task in ipairs(project.tasks) do
      if was_interrupted(task) then
        task.status = "pending"
      end
    end
  end)
end

return M
