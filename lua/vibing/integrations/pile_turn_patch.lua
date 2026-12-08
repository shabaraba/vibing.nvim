---@class Vibing.Integrations.PileTurnPatch
---`### Modified Files` の1行サマリは先頭3件しか名前を持たないので、全件は `Diff:` の patch から読む。
local M = {}

---@param buf number
---@return string|nil patch
---@return boolean fell_back カーソルのターンに patch が無く、最後の patch で代えた
function M.find_patch(buf)
  local PatchFinder = require("vibing.presentation.chat.modules.patch_finder")
  local fell_back = false
  if buf == vim.api.nvim_get_current_buf() then
    local near = PatchFinder.find_nearest_patch(buf)
    if near then
      return near, false
    end
    fell_back = true
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i = #lines, 1, -1 do
    local found = PatchFinder.parse_patch_line(lines[i])
    if found then
      return found, fell_back
    end
  end
  return nil, false
end

---@param patch_content string
---@param patch_path string
---@param fallback string
---@return string
local function base_dir_of(patch_content, patch_path, fallback)
  local from_header = require("vibing.ui.patch_viewer.parser").extract_base_dir(patch_content)
  if from_header then
    return from_header
  end
  return patch_path:match("^(.*)/%.vibing/diffs/[^/]+$") or fallback
end

---@param patch_path string
---@param fallback_base string
---@return string[] paths
---@return number skipped 存在しない（削除された）ファイルの数
function M.paths_from_patch(patch_path, fallback_base)
  local parser = require("vibing.ui.patch_viewer.parser")
  local content = parser.read_patch_file(patch_path)
  if not content then
    return {}, 0
  end

  local base = base_dir_of(content, patch_path, fallback_base)
  local paths, skipped, seen = {}, 0, {}
  for line in content:gmatch("[^\r\n]+") do
    local file = line:match("^diff %-%-git a/.+ b/(.+)$")
    if not file and line:match("^diff %-%-git ") then
      skipped = skipped + 1
    elseif file and not seen[file] then
      seen[file] = true
      local abs = file:sub(1, 1) == "/" and file or (base .. "/" .. file)
      if vim.fn.filereadable(abs) == 1 then
        table.insert(paths, abs)
      else
        skipped = skipped + 1
      end
    end
  end
  return paths, skipped
end

return M
