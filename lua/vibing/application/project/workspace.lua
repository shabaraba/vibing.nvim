local Fs = require("vibing.core.utils.fs")
local Git = require("vibing.core.utils.git")
local Store = require("vibing.infrastructure.storage.project_store")

local M = {}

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

---@param project_name string
---@param workspace string
---@return string
function M.branch(project_name, workspace)
  return project_name .. "/" .. workspace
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

  local repo_root = Git.get_root(repo_dir)
  if not repo_root then
    return on_ready(string.format("repo '%s' is not a git repository", task.repo))
  end

  local branch = M.branch(project_name, task.workspace)
  local worktree = ".vibing/worktrees/" .. branch
  local inside_repo = Git.get_relative_path(vim.fn.resolve(repo_dir), repo_root)
  local working_dir = (inside_repo and inside_repo ~= ".") and (worktree .. "/" .. inside_repo) or worktree
  local path = root .. "/" .. worktree
  if vim.fn.isdirectory(path) == 1 then
    return on_ready(nil, working_dir)
  end

  Fs.ensure_dir(vim.fn.fnamemodify(path, ":h"))
  vim.system(
    add_worktree_command(repo_root, branch, path, task.base),
    { cwd = repo_root, text = true },
    vim.schedule_wrap(function(result)
      if result.code ~= 0 then
        return on_ready("git worktree add failed: " .. vim.trim(result.stderr or ""))
      end
      on_ready(nil, working_dir)
    end)
  )
end

return M
