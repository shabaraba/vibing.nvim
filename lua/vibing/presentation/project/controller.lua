local ChatLocator = require("vibing.application.chat.chat_locator")
local Git = require("vibing.core.utils.git")
local ProjectRoot = require("vibing.application.project.project_root")
local Service = require("vibing.application.project.service")
local Store = require("vibing.infrastructure.storage.project_store")
local Supervisor = require("vibing.application.project.supervisor")
local notify = require("vibing.core.utils.notify")

local M = {}

---@param project Vibing.Project
---@return string[]
local function opening_message(project)
  local lines = {
    string.format("You coordinate the vibing.nvim project `%s`. Follow the vibing-project skill.", project.name),
    "",
    "Goal:",
  }
  vim.list_extend(lines, vim.split(project.goal, "\n", { plain = true }))
  return lines
end

---@param bufnr number
local function show_chat(bufnr)
  local win = vim.fn.bufwinid(bufnr)
  if win ~= -1 then
    vim.api.nvim_set_current_win(win)
  else
    vim.api.nvim_win_set_buf(0, bufnr)
  end
end

---@param project Vibing.Project
local function create_coordinator(project)
  local session = require("vibing.application.chat.use_case").create_new()
  local chat_buf = require("vibing.presentation.chat.view").render(session)
  chat_buf:update_frontmatter("project", project.name)
  vim.api.nvim_buf_set_lines(chat_buf.buf, -1, -1, false, opening_message(project))
  require("vibing.presentation.chat.modules.file_manager").save_buffer(chat_buf.buf)
  Service.set_coordinator(project.name, Git.to_display_path(vim.api.nvim_buf_get_name(chat_buf.buf)))
  show_chat(chat_buf.buf)
  vim.api.nvim_win_set_cursor(0, { vim.api.nvim_buf_line_count(chat_buf.buf), 0 })
end

---@param project Vibing.Project
---@return boolean
local function has_coordinator_chat(project)
  local entry = ChatLocator.resolve_all({ project.coordinator })[1]
  return entry ~= nil and vim.fn.filereadable(entry.abs) == 1
end

---@param name string
local function open(name)
  local project = Store.load(name)
  if has_coordinator_chat(project) then
    show_chat(ChatLocator.open(project.coordinator))
  else
    create_coordinator(project)
  end
  Supervisor.resume(name)
  require("vibing.presentation.project.overview").show(name)
end

---@param name string
local function create_then_open(name)
  Store.dir(name)
  vim.ui.input({ prompt = "Goal of " .. name .. ": " }, function(goal)
    if goal and vim.trim(goal) ~= "" then
      Store.create(name, vim.trim(goal))
      open(name)
    end
  end)
end

---@param args string
---@param act fun(name: string)
local function with_project(args, act)
  local function guarded(name)
    local ok, err = pcall(function()
      ProjectRoot.enter(name)
      ProjectRoot.run(name, function()
        act(name)
      end)
    end)
    if not ok then
      notify.error(tostring(err), "Project")
    end
  end

  local name = vim.trim(args)
  if name ~= "" then
    return guarded(name)
  end
  local names = Store.names()
  if #names == 0 then
    return notify.info("No projects yet. Create one with :VibingProject <name>", "Project")
  end
  vim.ui.select(names, { prompt = "Project" }, function(choice)
    if choice then
      guarded(choice)
    end
  end)
end

---@param args string
function M.handle_open(args)
  with_project(args, function(name)
    if Store.exists(name) then
      open(name)
    else
      create_then_open(name)
    end
  end)
end

---@param args string
function M.handle_pause(args)
  with_project(args, function(name)
    Service.set_state(name, "paused")
    notify.info(name .. " is paused. Running tasks finish; no new ones start.", "Project")
  end)
end

---@param args string
function M.handle_resume(args)
  with_project(args, function(name)
    Service.set_state(name, "active")
    notify.info(name .. " is active again.", "Project")
  end)
end

return M
