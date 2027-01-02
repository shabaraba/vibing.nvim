local ProjectPrompt = require("vibing.core.utils.project_system_prompt")
local Store = require("vibing.infrastructure.storage.project_store")
local TaskPlan = require("vibing.domain.project.task_plan")

local M = {}

---@param title string
---@param body string?
---@return string?
local function section(title, body)
  return body and body ~= "" and string.format("### %s\n\n%s", title, body) or nil
end

---@param project Vibing.Project
---@return {instructions: string?, memory: string?}
function M.shared_context(project)
  local paths = Store.paths(project.name)
  return {
    instructions = ProjectPrompt.read_file(paths.instructions, "Project instructions"),
    memory = ProjectPrompt.read_file(paths.memory_index, "Project memory index"),
  }
end

---@param project Vibing.Project
---@param task Vibing.Project.Task
---@return string?
local function prior_results(project, task)
  local index = TaskPlan.by_id(project.tasks)
  local lines = {}
  for _, id in ipairs(task.depends_on) do
    local dependency = index[id]
    table.insert(lines, string.format("- %s (%s): %s", id, dependency.title, dependency.summary or "done"))
  end
  return #lines > 0 and table.concat(lines, "\n") or nil
end

---@param task Vibing.Project.Task
---@return string
local function workspace_rule(task)
  if task.read_only then
    return "This task is read-only: do not modify the repository."
  end
  return string.format(
    "You work in the git worktree of workspace `%s`. Tasks sharing it run one at a time, and the next one "
      .. "continues from the files as you leave them, committed or not. Do not edit outside it.",
    task.workspace
  )
end

---@param paths {memory: string, files: string}
---@param bufnr number
---@return string
local function protocol(paths, bufnr)
  return table.concat({
    string.format(
      "- Notes other tasks need: files under `%s`, indexed by one line each in its MEMORY.md.",
      paths.memory
    ),
    string.format("- Deliverables that are not code changes: `%s`.", paths.files),
    string.format(
      "- As the last action of this task, call the vibing-nvim `nvim_project_report` tool with from_bufnr %d "
        .. "(your current chat buffer number), a status and a summary.",
      bufnr
    ),
    "  `done`: the goal holds and you checked it. `blocked`: a decision or access is missing. "
      .. "`failed`: it cannot be done as described.",
    "- That call is your report. Do not also send one with `nvim_chat_send_message`.",
  }, "\n")
end

---@param project Vibing.Project
---@param task Vibing.Project.Task
---@param bufnr number
---@return string
function M.compose(project, task, bufnr)
  local shared = M.shared_context(project)
  local parts = {
    string.format(
      "The vibing.nvim project harness assigned you task `%s` of project `%s`: %s",
      task.id,
      project.name,
      task.title
    ),
  }
  for _, part in ipairs({
    { "Project goal", project.goal },
    { "Project instructions", shared.instructions },
    { "Project memory index", shared.memory },
    { "Results this task builds on", prior_results(project, task) },
    { "Task", task.brief },
    { "Workspace", workspace_rule(task) },
    { "Sharing and reporting", protocol(Store.paths(project.name), bufnr) },
  }) do
    table.insert(parts, section(part[1], part[2]))
  end
  return table.concat(parts, "\n\n")
end

return M
