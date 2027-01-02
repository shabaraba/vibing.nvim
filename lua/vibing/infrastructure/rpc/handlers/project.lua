local Bufnr = require("vibing.infrastructure.rpc.handlers.bufnr")
local ProjectRoot = require("vibing.application.project.project_root")
local Service = require("vibing.application.project.service")
local Supervisor = require("vibing.application.project.supervisor")
local TaskReport = require("vibing.application.project.task_report")

local M = {}

---@param params table
---@return string project_name
---@return string? task_id
---@return number bufnr
local function caller(params)
  local bufnr = Bufnr.resolve_from_bufnr(params.from_bufnr)
  if not bufnr then
    error("Missing from_bufnr parameter (the calling chat must name itself)")
  end
  local name, task_id = Supervisor.membership(bufnr)
  if not name then
    error("This chat belongs to no vibing.nvim project. The user opens one with :VibingProject <name>")
  end
  return name, task_id, bufnr
end

---@param value any
---@return table
local function list(value)
  return type(value) == "table" and value or {}
end

function M.project_plan(params)
  params = params or {}
  local name, task_id = caller(params)
  if task_id then
    error("Only the project's coordinator chat can plan tasks; report what is missing with nvim_project_report")
  end
  return ProjectRoot.run(name, function()
    Service.plan(name, list(params.tasks), list(params.cancel))
    return Service.status(name)
  end)
end

function M.project_status(params)
  local name = caller(params or {})
  return ProjectRoot.run(name, function()
    return Service.status(name)
  end)
end

function M.project_report(params)
  params = params or {}
  local name, task_id, bufnr = caller(params)
  if not task_id then
    error("Only a chat the harness started for a task can report one")
  end
  if not TaskReport.REPORTABLE[params.status] then
    error("status must be one of: done, failed, blocked")
  end
  if type(params.summary) ~= "string" or vim.trim(params.summary) == "" then
    error("summary must be a non-empty string")
  end
  ProjectRoot.run(name, function()
    TaskReport.receive(name, task_id, bufnr, params.status, params.summary)
  end)
  return { project = name, task = task_id, status = params.status }
end

return M
