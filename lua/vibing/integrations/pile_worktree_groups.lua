local Events = require("vibing.core.events")

---Groups a worktree chat, and the files its turns change, under the worktree's branch name in
---pile.nvim. The group is a tab created with `focus = false`, so the current tab, buffer and
---layout stay as they are.
local M = {}

local REQUIRED_API = { "create_group", "find_group", "add_to_group" }

local function pile_api()
  local ok, api = pcall(require, "pile")
  if not ok or type(api) ~= "table" then
    return nil
  end
  for _, name in ipairs(REQUIRED_API) do
    if type(api[name]) ~= "function" then
      return nil
    end
  end
  return api
end

local function enabled()
  local config = require("vibing.config").get()
  return vim.tbl_get(config, "integrations", "pile", "worktree_groups") ~= false
    and vim.tbl_get(config, "integrations", "pile", "enabled") ~= false
end

---The branch directory below `.vibing/worktrees/` that contains `cwd`, as the group name.
---Read from the worktree's own path, so Neovim's cwd does not matter. The last `.vibing/worktrees/`
---wins: a worktree made inside another worktree is named relative to its own repository.
---@param cwd string|nil
---@return string|nil name
---@return string|nil worktree_root
function M.group_name(cwd)
  if not cwd or cwd == "" then
    return nil
  end
  local toplevel = require("vibing.core.utils.git").get_root(cwd)
  if not toplevel then
    return nil
  end
  local real = vim.fn.resolve(toplevel)
  local name = real:match(".*/%.vibing/worktrees/(.+)$")
  if not name then
    return nil
  end
  return name, real
end

local function chat_cwd(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local chat = require("vibing.presentation.chat.view").get_chat_buffer(bufnr)
  return chat and chat:get_cwd() or nil
end

---pile answers an explicit failure as `nil|false, err`. That is reported, once per message,
---because the integration would otherwise look like it does nothing; a pile that is missing or
---too old never gets here.
---@param err any
local function report(err)
  err = err == nil and "no reason given" or err
  require("vibing.core.utils.notify").warn_once(
    "pile_worktree_groups\0" .. tostring(err),
    "pile.nvim rejected the worktree group: " .. tostring(err)
  )
end

---Runs a pile call that answers `result, err`, reporting a thrown error or a refusal.
---@return any result nil when the call failed
local function call(fn, ...)
  local ok, result, err = pcall(fn, ...)
  if not ok then
    report(result)
    return nil
  end
  if result == nil or result == false then
    report(err)
    return nil
  end
  return result
end

---Adds `items` to the group `name`, creating the group if no tab has it. `create_group` takes
---buffers or paths, never both, so the caller names which one `items` is.
---@param name string
---@param field "bufs"|"paths"
---@param items (string|integer)[]
local function put(name, field, items)
  local api = pile_api()
  if not api then
    return
  end

  local ok, tab = pcall(api.find_group, name)
  if not ok then
    report(tab)
  elseif tab then
    call(api.add_to_group, tab, items)
  else
    call(api.create_group, { name = name, [field] = items, focus = false })
  end
end

---Puts the chat buffer in its worktree's group. Does nothing for a chat outside a worktree.
---@param bufnr integer
function M.sync(bufnr)
  if not enabled() or not pile_api() then
    return
  end
  local name = M.group_name(chat_cwd(bufnr))
  if name then
    put(name, "bufs", { bufnr })
  end
end

---Adds the files a turn changed to the chat's worktree group. Deleted files are skipped.
---@param bufnr integer|nil
---@param abs_files string[]
function M.add_files(bufnr, abs_files)
  if not bufnr or #abs_files == 0 or not enabled() or not pile_api() then
    return
  end
  local name, root = M.group_name(chat_cwd(bufnr))
  if not name then
    return
  end
  local prefix = root .. "/"
  local inside = vim.tbl_filter(function(path)
    return vim.uv.fs_stat(path) ~= nil and vim.fn.resolve(path):sub(1, #prefix) == prefix
  end, abs_files)
  if #inside > 0 then
    put(name, "paths", inside)
  end
end

---Schedules `sync`: a chat is registered while its window is still being set up.
---@param bufnr integer
function M.sync_later(bufnr)
  vim.schedule(function()
    pcall(M.sync, bufnr)
  end)
end

function M.setup()
  local group = vim.api.nvim_create_augroup("VibingPileWorktreeGroups", { clear = true })
  Events.on_response_done(group, "pile worktree groups", M.sync)
end

return M
