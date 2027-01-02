local Fs = require("vibing.core.utils.fs")
local Git = require("vibing.core.utils.git")
local GitSnapshot = require("vibing.core.utils.git_snapshot")
local Store = require("vibing.infrastructure.storage.project_store")
local WorktreeConstants = require("vibing.core.constants.worktree")

local M = {}

local BRANCH_PREFIX = "vibing/"

---@type table<string, (fun(err: string?))[]>
local waiting = {}

---@param repo_root string
---@param branch string
---@return boolean
local function branch_exists(repo_root, branch)
  local ref = "refs/heads/" .. branch
  return vim.system({ "git", "show-ref", "--verify", "--quiet", ref }, { cwd = repo_root }):wait().code == 0
end

---@param repo_root string
---@param branch string
---@param path string
---@param base string?
---@return string[]
local function add_worktree_command(repo_root, branch, path, base)
  if branch_exists(repo_root, branch) then
    return { "git", "worktree", "add", path, branch }
  end
  return { "git", "worktree", "add", "-b", branch, path, base or "HEAD" }
end

---@param repo_root string
---@param revision string
---@param descendant string
---@return string? err
local function missing_base(repo_root, revision, descendant)
  local command = { "git", "merge-base", "--is-ancestor", revision, descendant }
  if vim.system(command, { cwd = repo_root }):wait().code == 0 then
    return nil
  end
  return string.format("the workspace already exists and does not contain base '%s'; use a new workspace", revision)
end

---@param repo_root string
---@param path string
---@param branch string
---@param base string?
---@param on_ready fun(err: string?)
local function create_worktree(repo_root, path, branch, base, on_ready)
  if waiting[path] then
    table.insert(waiting[path], on_ready)
    return
  end
  if vim.fn.isdirectory(path) == 1 then
    return on_ready(base and missing_base(path, base, "HEAD"))
  end
  if base and branch_exists(repo_root, branch) then
    local err = missing_base(repo_root, base, "refs/heads/" .. branch)
    if err then
      return on_ready(err)
    end
  end

  local function finish(err)
    local callbacks = waiting[path]
    waiting[path] = nil
    for _, callback in ipairs(callbacks) do
      callback(err)
    end
  end
  waiting[path] = { on_ready }
  local started, start_err = pcall(function()
    Fs.ensure_dir(vim.fn.fnamemodify(path, ":h"))
    vim.system(
      add_worktree_command(repo_root, branch, path, base),
      { cwd = repo_root, text = true },
      vim.schedule_wrap(function(result)
        finish(result.code ~= 0 and "git worktree add failed: " .. vim.trim(result.stderr or "") or nil)
      end)
    )
  end)
  if not started then
    finish("could not create the worktree: " .. tostring(start_err))
  end
end

---@param project_name string
---@param task Vibing.Project.Task
---@param on_ready fun(err: string?, working_dir: string?)
function M.prepare(project_name, task, on_ready)
  local root = Store.root()
  local repo_dir = Git.resolve_working_dir(task.repo, root)
  if not repo_dir or vim.fn.isdirectory(repo_dir) == 0 then
    return on_ready(string.format("repo '%s' is not a directory inside %s", task.repo, root))
  end
  if task.read_only then
    return on_ready(nil, task.repo)
  end

  local repo_root = GitSnapshot.worktree_root(repo_dir)
  if not repo_root then
    return on_ready(string.format("repo '%s' is not a git repository", task.repo))
  end

  local workspace = project_name .. "/" .. task.workspace
  local worktree = WorktreeConstants.DIR .. workspace
  local inside_repo = Git.get_relative_path(vim.fn.resolve(repo_dir), repo_root)
  local working_dir = (inside_repo and inside_repo ~= ".") and (worktree .. "/" .. inside_repo) or worktree
  create_worktree(repo_root, root .. "/" .. worktree, BRANCH_PREFIX .. workspace, task.base, function(err)
    on_ready(err, not err and working_dir or nil)
  end)
end

return M
