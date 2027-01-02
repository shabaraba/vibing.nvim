local TaskInput = require("vibing.domain.project.task_input")

---@alias Vibing.Project.TaskStatus "pending"|"running"|"blocked"|"done"|"failed"|"cancelled"

---@class Vibing.Project.Task
---@field id string
---@field title string
---@field brief string
---@field depends_on string[]
---@field repo string
---@field workspace string?
---@field read_only boolean
---@field base string?
---@field agent string?
---@field model string?
---@field effort string?
---@field profile string?
---@field status Vibing.Project.TaskStatus
---@field chat string?
---@field summary string?
---@field stalled boolean?

local M = {}

---@param tasks Vibing.Project.Task[]
---@return table<string, Vibing.Project.Task>
function M.by_id(tasks)
  local index = {}
  for _, task in ipairs(tasks) do
    index[task.id] = task
  end
  return index
end

---@param tasks Vibing.Project.Task[]
---@param index table<string, Vibing.Project.Task>
local function reject_cycles(tasks, index)
  local state = {}
  local function visit(task)
    if state[task.id] == "done" then
      return
    end
    if state[task.id] == "open" then
      error("Task '" .. task.id .. "' depends on itself through a cycle", 0)
    end
    state[task.id] = "open"
    for _, dependency in ipairs(task.depends_on) do
      visit(index[dependency])
    end
    state[task.id] = "done"
  end
  for _, task in ipairs(tasks) do
    visit(task)
  end
end

---@param task Vibing.Project.Task
---@param dependency Vibing.Project.Task
---@param repository_of fun(repo: string): string
local function reject_invisible_dependency(task, dependency, repository_of)
  local sees_changes = dependency.read_only
    or repository_of(task.repo) ~= repository_of(dependency.repo)
    or task.workspace == dependency.workspace
    or task.base ~= nil
  if not sees_changes then
    error(
      string.format(
        "Task '%s' would not see the changes of '%s': they use different worktrees of the same repository. "
          .. "Give both workspace '%s', or set base to a revision that contains those changes",
        task.id,
        dependency.id,
        dependency.workspace
      ),
      0
    )
  end
end

---@param tasks Vibing.Project.Task[]
---@param repository_of fun(repo: string): string
local function reject_shared_workspace_across_repos(tasks, repository_of)
  local repo_of = {}
  for _, task in ipairs(tasks) do
    if task.workspace then
      local known = repo_of[task.workspace]
      if known and repository_of(known) ~= repository_of(task.repo) then
        error(
          string.format("Workspace '%s' cannot span two repositories (%s, %s)", task.workspace, known, task.repo),
          0
        )
      end
      repo_of[task.workspace] = task.repo
    end
  end
end

---@param existing Vibing.Project.Task[]
---@param additions table[]
---@param repository_of (fun(repo: string): string)? which git repository a path belongs to
---@return Vibing.Project.Task[]
function M.extend(existing, additions, repository_of)
  repository_of = repository_of or function(repo)
    return repo
  end
  local tasks = vim.deepcopy(existing)
  local index = M.by_id(tasks)
  for _, input in ipairs(additions) do
    local task = TaskInput.normalize(input)
    if index[task.id] then
      error("Task '" .. task.id .. "' already exists in this project", 0)
    end
    for _, dependency in ipairs(task.depends_on) do
      if index[dependency] and index[dependency].status == "cancelled" then
        error(string.format("Task '%s' depends on cancelled task '%s'", task.id, dependency), 0)
      end
    end
    index[task.id] = task
    table.insert(tasks, task)
  end

  for _, task in ipairs(tasks) do
    for _, id in ipairs(task.depends_on) do
      if not index[id] then
        error(string.format("Task '%s' depends on unknown task '%s'", task.id, id), 0)
      end
      reject_invisible_dependency(task, index[id], repository_of)
    end
  end
  reject_cycles(tasks, index)
  reject_shared_workspace_across_repos(tasks, repository_of)
  return tasks
end

return M
