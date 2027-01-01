---`## handoff-state` セクションの挿入と抽出。
---
---`## summary`（`summary_inserter`）とは別物である。summary は「この会話で何が決まったか」を
---人間が後から読むための記録で、handoff-state は「セッションを捨てても作業を続けられる状態」を
---機械引き継ぎできる形で保つためのもので、責務が違う。見た目が似ていても1つのセクションに
---混ぜると、要約の更新（全文再生成）が引き継ぎ状態を消し、引き継ぎの増分更新が要約を壊す。
---
---配置は summary と同じく `# Vibing Chat` の直下（最初の `---` の手前）。summary ブロックの
---直後に置くことで、summary の終端判定（次の `## ` 見出しで終わる）がそのまま効く。
local M = {}

local MarkdownFence = require("vibing.core.utils.markdown_fence")
local notify = require("vibing.core.utils.notify")

local HEADING_PATTERN = "^##%s*handoff%-state"

---@param lines string[]
---@return number? vibing_chat_line 1-indexed line number
---@return number? separator_line 1-indexed line number
local function find_insertion_points(lines)
  local vibing_chat_line = nil
  local in_frontmatter = false

  for i, line in ipairs(lines) do
    if i == 1 and line == "---" then
      in_frontmatter = true
    elseif in_frontmatter and line == "---" then
      in_frontmatter = false
    elseif not in_frontmatter then
      if line:match("^# Vibing Chat") then
        vibing_chat_line = i
      elseif vibing_chat_line and line:match("^%-%-%-$") then
        return vibing_chat_line, i
      end
    end
  end

  return vibing_chat_line, nil
end

---@param lines string[]
---@param start_line number 1-indexed search start
---@param end_line number 1-indexed search end
---@return number? section_start 1-indexed start line
---@return number? section_end 1-indexed end line (inclusive)
local function find_handoff_section(lines, start_line, end_line)
  local section_start = nil

  for i = start_line, end_line do
    local line = lines[i]
    if line:lower():match(HEADING_PATTERN) then
      section_start = i
    elseif section_start and (line:match("^##%s") or line:match("^%-%-%-$")) then
      return section_start, i - 1
    end
  end

  if section_start then
    return section_start, end_line - 1
  end

  return nil, nil
end

---@param content string
---@return string[]? lines Nil if invalid format
local function prepare_lines(content)
  local lines = vim.split(content, "\n", { plain = true })

  while #lines > 0 and vim.trim(lines[1]) == "" do
    table.remove(lines, 1)
  end
  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    table.remove(lines)
  end

  if #lines == 0 or not lines[1]:lower():match(HEADING_PATTERN) then
    return nil
  end

  -- 生成結果がセクション境界を壊す形なら丸ごと拒否する。内側の `## ` 見出しや単独の
  -- `---` 行は抽出側で終端とみなされ、尾が孤児化する上に本文が消えたように見える。
  -- 見出しだけの出力も、本文が空では抽出が nil を返すため「書けたのに消えた」状態になる。
  -- 呼び出し側は失敗として最後の正常状態を保持する側に倒れる（`handoff_state` 参照）。
  local has_body = false
  for i = 2, #lines do
    local line = lines[i]
    if line:match("^##%s") or vim.trim(line) == "---" then
      return nil
    end
    if vim.trim(line) ~= "" then
      has_body = true
    end
  end
  if not has_body then
    return nil
  end

  lines = MarkdownFence.normalize(lines)

  table.insert(lines, "")
  return lines
end

---Insert or update the handoff-state section in buffer.
---
---無い場合は `---` セパレータの手前に（＝ summary の後ろに）入れる。
---@param buf number Buffer number
---@param content string Model-generated state (must start with `## handoff-state`)
---@return boolean success
function M.insert_or_update(buf, content)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    notify.error("Invalid buffer")
    return false
  end

  local all_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local vibing_chat_line, separator_line = find_insertion_points(all_lines)

  if not vibing_chat_line or not separator_line then
    notify.error("Cannot find insertion points (# Vibing Chat or ---)")
    return false
  end

  local section_start, section_end = find_handoff_section(all_lines, vibing_chat_line, separator_line)
  local section_lines = prepare_lines(content)

  if not section_lines then
    notify.error(
      "Invalid handoff-state format: must start with '## handoff-state', have a body, and contain no level-2 headings or '---' lines"
    )
    return false
  end

  if section_start and section_end then
    vim.api.nvim_buf_set_lines(buf, section_start - 1, section_end, false, section_lines)
  else
    -- セパレータの手前に入れる。直前が summary 本体なら空行で区切り、末尾の空行は
    -- `prepare_lines` が付けたものがセパレータとの区切りになる
    table.insert(section_lines, 1, "")
    vim.api.nvim_buf_set_lines(buf, separator_line - 1, separator_line - 1, false, section_lines)
  end

  return true
end

---バッファから `## handoff-state` セクションを取り出す。
---@param buf number バッファ番号
---@return string? state 見出しを含む本文。無ければ（見出しだけで本文が空でも）nil
function M.extract(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end

  local all_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local vibing_chat_line, separator_line = find_insertion_points(all_lines)

  if not vibing_chat_line or not separator_line then
    return nil
  end

  local section_start, section_end = find_handoff_section(all_lines, vibing_chat_line, separator_line)

  if not section_start or not section_end then
    return nil
  end

  local body = vim.trim(table.concat(vim.list_slice(all_lines, section_start + 1, section_end), "\n"))
  if body == "" then
    return nil
  end

  return vim.trim(all_lines[section_start]) .. "\n\n" .. body
end

return M
