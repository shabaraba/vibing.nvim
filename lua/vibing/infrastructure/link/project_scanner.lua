local Git = require("vibing.core.utils.git")
local PathSanitizer = require("vibing.domain.security.path_sanitizer")
local Scanner = require("vibing.infrastructure.link.scanner")
local Store = require("vibing.infrastructure.storage.project_store")

---@class Vibing.Infrastructure.Link.ProjectScanner : Vibing.Infrastructure.Link.Scanner
local ProjectScanner = {}
ProjectScanner.__index = ProjectScanner
setmetatable(ProjectScanner, { __index = Scanner })

---@return Vibing.Infrastructure.Link.ProjectScanner
function ProjectScanner.new()
  return setmetatable({}, ProjectScanner)
end

---@return string[]
function ProjectScanner:find_target_files()
  return Store.state_files()
end

---@param target_path string
---@return fun(display_path: string?): boolean
function ProjectScanner:matcher(target_path)
  local target = PathSanitizer.normalize(target_path)
  return function(display_path)
    return display_path ~= nil
      and PathSanitizer.normalize(Git.from_display_path(display_path, self:git_root())) == target
  end
end

---@param file_path string
---@param target_path string
---@return boolean
function ProjectScanner:contains_link(file_path, target_path)
  local ok, project = pcall(Store.load, Store.name_of(file_path))
  if not ok then
    return false
  end
  local is_target = self:matcher(target_path)
  return is_target(project.coordinator)
    or vim.iter(project.tasks):any(function(task)
      return is_target(task.chat)
    end)
end

---@param file_path string
---@param old_path string
---@param new_path string
---@return boolean success
---@return string? error
function ProjectScanner:update_link(file_path, old_path, new_path)
  local is_target = self:matcher(old_path)
  local renamed = Git.to_display_path(new_path, self:git_root())
  local ok, err = pcall(Store.update, Store.name_of(file_path), function(project)
    if is_target(project.coordinator) then
      project.coordinator = renamed
    end
    for _, task in ipairs(project.tasks) do
      if is_target(task.chat) then
        task.chat = renamed
      end
    end
  end)
  return ok, not ok and tostring(err) or nil
end

return ProjectScanner
