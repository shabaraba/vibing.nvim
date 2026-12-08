---@class Vibing.Integrations.PileTurnGroup
local M = {}

local REQUIRED_API = {
  "create_group",
  "find_group",
  "add_to_group",
  "remove_from_group",
  "set_group_order",
  "get_groups",
}

local NAME_PREFIX = "vibing: "

---@type table<string, string> グループ名 -> それを使っているチャットのパス
local owners = {}

function M._reset_owners()
  owners = {}
end

---@return table|nil api
---@return string|nil reason
local function pile_api()
  local ok, api = pcall(require, "pile")
  if not ok or type(api) ~= "table" then
    return nil, "pile.nvim is not installed"
  end
  for _, name in ipairs(REQUIRED_API) do
    if type(api[name]) ~= "function" then
      return nil, "pile.nvim is too old to manage groups (missing `" .. name .. "`); update it"
    end
  end
  return api, nil
end

---別のチャットが使っている名前は避ける。stem、親ディレクトリ付き、パスのハッシュ付きの順に試す。
---@param buf number
---@return string
function M.group_name(buf)
  local path = vim.api.nvim_buf_get_name(buf)
  local stem = vim.fn.fnamemodify(path, ":t:r")
  local parent = vim.fn.fnamemodify(path, ":h:t")
  local candidates = {
    NAME_PREFIX .. stem,
    string.format("%s%s [%s]", NAME_PREFIX, stem, parent),
    string.format("%s%s [%s]", NAME_PREFIX, stem, vim.fn.sha256(path):sub(1, 8)),
  }
  local name = candidates[#candidates]
  for _, candidate in ipairs(candidates) do
    if owners[candidate] == nil or owners[candidate] == path then
      name = candidate
      break
    end
  end
  owners[name] = path
  return name
end

---先に足してから外す。グループが空になる瞬間があると、その窓は空バッファに切り替わる。
---@param api table
---@param name string
---@param paths string[]
---@return boolean ok
---@return string|nil err
local function show(api, name, paths)
  local tab = api.find_group(name)
  if not tab then
    local created, err = api.create_group({ name = name, paths = paths, focus = false })
    if not created then
      return false, err
    end
    return true, nil
  end

  local ok, err = api.add_to_group(tab, paths)
  if not ok then
    return false, err
  end

  local wanted = {}
  for _, path in ipairs(paths) do
    table.insert(wanted, vim.fn.bufadd(path))
  end
  local keep = {}
  for _, bufnr in ipairs(wanted) do
    keep[bufnr] = true
  end

  for _, group in ipairs(api.get_groups()) do
    if group.tab == tab then
      local stale = {}
      for _, buffer in ipairs(group.buffers) do
        if not keep[buffer.buf] then
          table.insert(stale, buffer.buf)
        end
      end
      if #stale > 0 then
        ok, err = api.remove_from_group(tab, stale)
        if not ok then
          return false, err
        end
      end
    end
  end

  ok, err = api.set_group_order(tab, wanted)
  if not ok then
    return false, err
  end
  return true, nil
end

---@param buf number|nil チャットバッファ（省略時は現在のバッファ）
function M.open(buf)
  local notify = require("vibing.core.utils.notify")
  buf = buf or vim.api.nvim_get_current_buf()

  local chat = require("vibing.presentation.chat.view").get_chat_buffer(buf)
  if not chat then
    notify.warn("Not in a vibing chat buffer")
    return
  end

  if vim.tbl_get(require("vibing.config").get(), "integrations", "pile", "enabled") == false then
    notify.info("integrations.pile.enabled is false; the modified files were not opened as a group")
    return
  end

  local api, reason = pile_api()
  if not api then
    notify.info(reason .. "; the modified files were not opened as a group")
    return
  end

  local patch, fell_back = require("vibing.integrations.pile_turn_patch").find_patch(buf)
  if not patch then
    notify.info("No modified files found in this chat")
    return
  end

  local cwd = chat:get_cwd()
  if patch:sub(1, 1) ~= "/" then
    patch = cwd .. "/" .. patch
  end
  local paths, skipped = require("vibing.integrations.pile_turn_patch").paths_from_patch(patch, cwd)
  if #paths == 0 then
    notify.info("None of the turn's modified files exist any more")
    return
  end

  local name = M.group_name(buf)
  local ok, err = show(api, name, paths)
  if not ok then
    notify.warn("Could not update the pile group: " .. tostring(err))
    return
  end

  local message = string.format("Pile group '%s': %d file%s", name, #paths, #paths == 1 and "" or "s")
  if skipped > 0 then
    message = message .. string.format(" (%d deleted file%s left out)", skipped, skipped == 1 and "" or "s")
  end
  if fell_back then
    message = message .. "; no patch at the cursor's turn, so the latest turn was used"
  end
  notify.info(message)
end

return M
