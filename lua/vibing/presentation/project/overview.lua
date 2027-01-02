local ChatLocator = require("vibing.application.chat.chat_locator")
local ChatStatus = require("vibing.presentation.chat.modules.chat_status")
local Events = require("vibing.core.events")
local OverviewLines = require("vibing.presentation.project.overview_lines")
local Store = require("vibing.infrastructure.storage.project_store")

local M = {}

local WIDTH = 48

---@type table<number, table<number, string>>
local chats_by_buffer = {}

---@param chat string
---@return string?
local function status_of(chat)
  local bufnr = ChatLocator.resolve_all({ chat })[1].bufnr
  return bufnr and ChatStatus.get(bufnr) or nil
end

---@param bufnr number
---@param name string
local function refresh(bufnr, name)
  local lines, chat_at_line = OverviewLines.render(Store.load(name), status_of)
  chats_by_buffer[bufnr] = chat_at_line
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
end

---@param bufnr number
local function open_chat_under_cursor(bufnr)
  local chat = chats_by_buffer[bufnr][vim.api.nvim_win_get_cursor(0)[1]]
  if not chat then
    return require("vibing.core.utils.notify").info("This line has no chat yet", "Project")
  end
  local chat_bufnr = ChatLocator.open(chat)
  vim.cmd("wincmd p")
  vim.api.nvim_win_set_buf(0, chat_bufnr)
end

---@param bufnr number
---@param name string
local function keep_refreshed(bufnr, name)
  local group = vim.api.nvim_create_augroup("VibingProjectOverview" .. bufnr, { clear = true })
  local refresh_soon = vim.schedule_wrap(function()
    if vim.api.nvim_buf_is_valid(bufnr) then
      refresh(bufnr, name)
    end
  end)
  Events.on_project_changed(group, function(changed)
    if changed == name then
      refresh_soon()
    end
  end)
  Events.on_response_done(group, "project overview", refresh_soon)
  vim.api.nvim_create_autocmd("BufEnter", { group = group, buffer = bufnr, callback = refresh_soon })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      chats_by_buffer[bufnr] = nil
      vim.schedule(function()
        pcall(vim.api.nvim_del_augroup_by_id, group)
      end)
    end,
  })
end

---@param name string
---@return string
local function buffer_name(name)
  return "vibing-project://" .. name
end

---@param name string
---@return number?
local function visible_buffer(name)
  return vim.iter(vim.api.nvim_list_bufs()):find(function(bufnr)
    return vim.api.nvim_buf_get_name(bufnr) == buffer_name(name) and vim.fn.bufwinid(bufnr) ~= -1
  end)
end

---@param name string
---@return number bufnr
local function create_buffer(name)
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(bufnr, buffer_name(name))
  vim.bo[bufnr].bufhidden = "wipe"
  vim.bo[bufnr].filetype = "markdown"
  vim.keymap.set("n", "<CR>", function()
    open_chat_under_cursor(bufnr)
  end, { buffer = bufnr, desc = "Open this task's chat" })
  vim.keymap.set("n", "r", function()
    refresh(bufnr, name)
  end, { buffer = bufnr, desc = "Refresh the project overview" })
  vim.keymap.set("n", "q", "<cmd>close<CR>", { buffer = bufnr, desc = "Close the project overview" })
  keep_refreshed(bufnr, name)
  return bufnr
end

---@param name string
function M.show(name)
  local shown = visible_buffer(name)
  if shown then
    return refresh(shown, name)
  end
  local bufnr = create_buffer(name)
  refresh(bufnr, name)
  vim.api.nvim_open_win(bufnr, false, { split = "right", width = WIDTH })
end

return M
