---@class Vibing.Core.Utils.Yaml
---チャットfrontmatterが読み書きするYAMLの部分集合を、1つの実装で往復させる（#717）。
---
---対応するのはこのプラグインが実際に書く形だけ — スカラー、ブロックマップ、ブロック
---シーケンス、**シーケンスの要素がマップになる入れ子**、そして複数行文字列のリテラル
---ブロックスカラー（`|` / `|-` / `|+`）。フロー記法(`[a, b]`)、アンカー、複数ドキュメント、
---折り畳みブロックスカラー(`>`)は読まない。YAML仕様への準拠が目的ではなく、
---「同じ入力に対して1つの答えを返す場所が1箇所しかない」ことが目的。
---
---ブロックスカラーが要るのは引き継ぎ状態（`handoff_state`）をfrontmatterに持つため。
---複数行本文を通常スカラーで書くと、引用符付きの1行に改行が混ざって壊れるため、
---書き出しは常にブロックスカラーに寄せる（読み戻しはchomping指示子通りに末尾改行を決める）。
---
---入れ子を扱えることが要件なのは、`orchestrated` のエントリが `path` と `task` を持つため
---（#696のときは行指向パーサーの制約から `<path>|<task>` という独自エンコードで回避していた）。
---@module "vibing.core.utils.yaml"
local M = {}

local INDENT_STEP = 2

---プレーンスカラーとして書けない値。引用符で囲まないと読み戻したときに別物になる
---
---`#` は**前に空白がある場合だけ**コメント開始なので、`PR #688` のような値は途中に
---現れた時点で引用が要る。`true` / 数字は文字列として書いたつもりの値が bool / number に
---化けるため、見た目が同じでも引用する
---@param value string
---@return boolean
local function needs_quote(value)
  if value == "" or value ~= vim.trim(value) then
    return true
  end
  if value:find(": ", 1, true) or value:sub(-1) == ":" then
    return true
  end
  if value:find(" #", 1, true) then
    return true
  end
  if value:find("^[%-%?:,%[%]{}#&%*!|>'\"%%@`]") then
    return true
  end
  -- `~` と `null` は**引用しない**。素のYAMLならどちらもnullだが、このプラグインは
  -- `session_id: ~` を「まだセッションが無い」の目印として文字列で読み書きしてきた。
  -- ここで引用すると `"~"` に変わり、既存のチャットファイルと綴りが食い違う
  if value == "true" or value == "false" then
    return true
  end
  return value:match("^%d+$") ~= nil
end

---@param value any
---@return string
local function encode_scalar(value)
  if type(value) == "boolean" then
    return value and "true" or "false"
  end
  if type(value) == "number" then
    return tostring(value)
  end

  local text = tostring(value)
  if not needs_quote(text) then
    return text
  end
  return '"' .. text:gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

---@param text string 引用符を外した中身
---@return string
local function unescape_double(text)
  return (text:gsub("\\(.)", function(char)
    if char == "n" then
      return "\n"
    elseif char == "t" then
      return "\t"
    end
    return char
  end))
end

---@param text string
---@return string|number|boolean|table|nil
local function decode_scalar(text)
  text = vim.trim(text)
  if text == "" then
    return nil
  end

  local double = text:match('^"(.*)"$')
  if double then
    return unescape_double(double)
  end
  local single = text:match("^'(.*)'$")
  if single then
    return (single:gsub("''", "'"))
  end

  if text == "true" then
    return true
  elseif text == "false" then
    return false
  elseif text == "[]" or text == "{}" then
    return {}
  elseif text:match("^%d+$") then
    return tonumber(text)
  end
  return text
end

---@param line string
---@return integer indent
---@return string content
local function split_indent(line)
  local spaces, rest = line:match("^( *)(.*)$")
  return #spaces, rest
end

---空行とコメント行を飛ばして、次に意味のある行の番号を返す
---@param lines string[]
---@param index integer
---@return integer?
local function significant(lines, index)
  while index <= #lines do
    local line = lines[index]
    if not line:match("^%s*$") and not line:match("^%s*#") then
      return index
    end
    index = index + 1
  end
  return nil
end

---リテラルブロックスカラーのヘッダー（`|`、`|-`、`|+`、任意でインデント指定子の数字つき）かどうか。`> は読まない
---@param text string
---@return boolean
local function is_block_header(text)
  local trimmed = vim.trim(text)
  return trimmed:match("^[|][%-%+]?%d?$") ~= nil or trimmed:match("^|%d[%-%+]?$") ~= nil
end

---ブロックスカラー本文を読む。ヘッダー行の次から、親のインデントより深い行と空行が続く限りが本文。
---
---基準インデントは最初の非空行から決める（書き手の字下げに寄せる）。空行は本文の一部として
---取り込み、末尾の扱いはchomping指示子が決める: `-` は末尾改行を全て落とし、無指定は1つに
---詰め（clip）、`+` はそのまま保つ。途中の行頭の `#` や `---` は字下げされていればただの本文。
---@param lines string[]
---@param index integer ヘッダー行の番号
---@param indent integer 親キー／要素のインデント
---@param header string `|` / `|-` / `|+`
---@return string value
---@return integer next_index
local function parse_block_scalar(lines, index, indent, header)
  -- chomping指示子とインデント指定子はどちらが先でも読む（`|-2` / `|2-` の両方）。
  -- 指定子があれば基準字下げは親+指定子で固定され、本文先頭の空白を食べない
  local chomp = ""
  local explicit = nil
  for c in header:sub(2):gmatch(".") do
    if c:match("%d") then
      explicit = tonumber(c)
    elseif c == "-" or c == "+" then
      chomp = c
    end
  end
  local content = {}
  local base = explicit and (indent + explicit) or nil
  local i = index + 1

  while i <= #lines do
    local line = lines[i]
    if line:match("^%s*$") then
      content[#content + 1] = (base and #line > base) and line:sub(base + 1) or ""
      i = i + 1
    else
      local line_indent = split_indent(line)
      if line_indent <= indent then
        break
      end
      base = base or line_indent
      content[#content + 1] = line:sub(math.min(base, line_indent) + 1)
      i = i + 1
    end
  end

  local raw = ""
  for _, content_line in ipairs(content) do
    raw = raw .. content_line .. "\n"
  end
  if chomp == "-" then
    return (raw:gsub("\n*$", "")), i
  elseif chomp == "+" then
    return raw, i
  elseif raw == "" then
    return "", i
  end
  return (raw:gsub("\n*$", "")) .. "\n", i
end

---@param content string
---@return boolean
local function is_sequence_line(content)
  return content == "-" or content:match("^%-%s") ~= nil
end

local parse_map, parse_sequence

---値を持たないキーの中身を、次の行のインデントから決める
---@param lines string[]
---@param index integer キー行の番号
---@param indent integer キー行のインデント
---@return table value
---@return integer next_index
local function parse_nested(lines, index, indent)
  local child = significant(lines, index + 1)
  if not child then
    return {}, index + 1
  end

  local child_indent, child_content = split_indent(lines[child])
  if child_indent <= indent then
    -- 値も子も無い `key:` は空リストとして読む（`orchestrated:` の往復がこれ）
    return {}, index + 1
  end

  if is_sequence_line(child_content) then
    return parse_sequence(lines, child, child_indent)
  end
  return parse_map(lines, child, child_indent)
end

---@param lines string[]
---@param index integer
---@param indent integer
---@return table map
---@return integer next_index
function parse_map(lines, index, indent)
  local map = {}

  while true do
    local i = significant(lines, index)
    if not i then
      return map, #lines + 1
    end

    local line_indent, content = split_indent(lines[i])
    if line_indent ~= indent or is_sequence_line(content) then
      return map, i
    end

    local key, inline = content:match("^([%w%.%_%-]+):%s*(.*)$")
    if not key then
      -- 読めない行は落とす。frontmatterは手で書けるので、1行の書き損じで
      -- 残り全部を失うより、その行だけ無かったことにするほうが被害が小さい
      index = i + 1
    elseif inline ~= "" and is_block_header(inline) then
      map[key], index = parse_block_scalar(lines, i, indent, vim.trim(inline))
    elseif inline ~= "" then
      map[key] = decode_scalar(inline)
      index = i + 1
    else
      map[key], index = parse_nested(lines, i, indent)
    end
  end
end

---@param lines string[]
---@param index integer
---@param indent integer
---@return table sequence
---@return integer next_index
function parse_sequence(lines, index, indent)
  local sequence = {}

  while true do
    local i = significant(lines, index)
    if not i then
      return sequence, #lines + 1
    end

    local line_indent, content = split_indent(lines[i])
    if line_indent ~= indent or not is_sequence_line(content) then
      return sequence, i
    end

    local item = content:match("^%-%s*(.*)$")
    -- `- ` の直後がキーなら、この要素はマップ。要素の基準インデントは `-` を空白で
    -- 埋めた位置なので、続きの行（`    task: ...`）がそのまま同じマップに入る
    local item_indent = indent + (#content - #item)

    if item ~= "" and item:match("^[%w%.%_%-]+:") then
      lines[i] = string.rep(" ", item_indent) .. item
      local entry
      entry, index = parse_map(lines, i, item_indent)
      table.insert(sequence, entry)
    elseif item ~= "" and is_block_header(item) then
      local value
      value, index = parse_block_scalar(lines, i, indent, vim.trim(item))
      table.insert(sequence, value)
    elseif item ~= "" then
      table.insert(sequence, decode_scalar(item))
      index = i + 1
    else
      local nested
      nested, index = parse_nested(lines, i, indent)
      table.insert(sequence, nested)
    end
  end
end

---YAMLのブロックを読む
---@param source string|string[] frontmatterの中身（開始/終了の`---`は含めない）
---@return table
function M.decode(source)
  local lines = type(source) == "string" and vim.split(source, "\n", { plain = true }) or vim.list_slice(source)
  if #lines == 0 then
    return {}
  end
  return (parse_map(lines, 1, 0))
end

---@param tbl table
---@param priority table<string, integer>
---@return string[]
local function sorted_keys(tbl, priority)
  local keys = {}
  for key in pairs(tbl) do
    table.insert(keys, key)
  end

  table.sort(keys, function(a, b)
    local pa, pb = priority[a] or math.huge, priority[b] or math.huge
    if pa ~= pb then
      return pa < pb
    end
    return a < b
  end)

  return keys
end

---空テーブルはリストとして書く。マップとリストの区別が付かない唯一の形で、
---このプラグインが空で持つのは常にリスト（`permissions_allow` / `orchestrated`）
---@param value table
---@return boolean
local function is_sequence(value)
  return #value > 0 or next(value) == nil
end

local encode_map, encode_sequence

---複数行文字列をリテラルブロックスカラーとして書く。末尾改行の数で指示子を決める:
---0個は `|-`、1個は `|`（clip）、2個以上は `|+`（keep）。読み戻しと往復させるための対。
---@param text string
---@return string header
---@return string[] body_lines 指示子を除いた本文行（末尾改行の分は最終要素として落とす）
local function block_scalar_parts(text)
  local trailing = 0
  for i = #text, 1, -1 do
    if text:sub(i, i) ~= "\n" then
      break
    end
    trailing = trailing + 1
  end

  local lines = vim.split(text, "\n", { plain = true })
  if trailing > 0 then
    -- 末尾の改行1つにつき、分割の最後にできる空要素が1つ過剰になる
    table.remove(lines)
  end

  local chomp = trailing == 0 and "-" or trailing == 1 and "" or "+"
  local header = "|" .. chomp

  -- 本文の先頭の実質行が空白で始まると、読み戻しの字下げ自動判定がその空白まで
  -- 構造字下げとして食べてしまう。インデント指定子で字下げを固定して往復させる
  for _, line in ipairs(lines) do
    if vim.trim(line) ~= "" then
      if line:sub(1, 1) == " " then
        header = header .. INDENT_STEP
      end
      break
    elseif line ~= "" then
      header = header .. INDENT_STEP
      break
    end
  end

  return header, lines
end

---@param value any
---@return boolean
local function is_block_string(value)
  return type(value) == "string" and value:find("\n", 1, true) ~= nil
end

---@param lines string[]
---@param indent integer 本文のインデント
---@param out string[]
local function append_block_lines(lines, indent, out)
  local pad = string.rep(" ", indent)
  for _, line in ipairs(lines) do
    -- 空行は字下げなしで書く（末尾空白を作らない）。読み戻しでは空行として本文に入る
    table.insert(out, line == "" and "" or pad .. line)
  end
end

---@param map table
---@param indent integer
---@param out string[]
---@param priority table<string, integer>
---@param nested_orders table<string, table<string, integer>>?
function encode_map(map, indent, out, priority, nested_orders)
  local pad = string.rep(" ", indent)

  for _, key in ipairs(sorted_keys(map, priority)) do
    local value = map[key]
    if is_block_string(value) then
      local header, body_lines = block_scalar_parts(value)
      table.insert(out, pad .. key .. ": " .. header)
      append_block_lines(body_lines, indent + INDENT_STEP, out)
    elseif type(value) ~= "table" then
      table.insert(out, pad .. key .. ": " .. encode_scalar(value))
    elseif is_sequence(value) then
      table.insert(out, pad .. key .. ":")
      encode_sequence(value, indent + INDENT_STEP, out, (nested_orders and nested_orders[key]) or priority, nested_orders)
    else
      table.insert(out, pad .. key .. ":")
      encode_map(value, indent + INDENT_STEP, out, (nested_orders and nested_orders[key]) or priority, nested_orders)
    end
  end
end

---@param sequence table
---@param indent integer
---@param out string[]
---@param priority table<string, integer>
---@param nested_orders table<string, table<string, integer>>?
function encode_sequence(sequence, indent, out, priority, nested_orders)
  local pad = string.rep(" ", indent)

  for _, item in ipairs(sequence) do
    if is_block_string(item) then
      local header, body_lines = block_scalar_parts(item)
      table.insert(out, pad .. "- " .. header)
      append_block_lines(body_lines, indent + INDENT_STEP, out)
    elseif type(item) ~= "table" then
      table.insert(out, pad .. "- " .. encode_scalar(item))
    else
      -- マップ要素は1段深いインデントで書いてから、先頭行の空白2つを `- ` に差し替える。
      -- `- ` が2文字なので桁は動かず、続きの行はそのまま要素の中身として読み戻る
      local nested = {}
      encode_map(item, indent + INDENT_STEP, nested, priority, nested_orders)
      if #nested > 0 then
        nested[1] = pad .. "- " .. nested[1]:sub(indent + INDENT_STEP + 1)
        vim.list_extend(out, nested)
      end
    end
  end
end

---テーブルをYAMLのブロックに書き出す
---@param data table
---@param key_order? string[] この順に前へ出す。載っていないキーは後ろにアルファベット順
---@param nested_key_order? table<string, string[]> フィールド名ごとの、そのマップ内でのキー順
---@return string[] lines
function M.encode(data, key_order, nested_key_order)
  local priority = {}
  for index, key in ipairs(key_order or {}) do
    priority[key] = index
  end

  local nested_orders = {}
  for field, order in pairs(nested_key_order or {}) do
    local field_priority = {}
    for index, key in ipairs(order) do
      field_priority[key] = index
    end
    nested_orders[field] = field_priority
  end

  local lines = {}
  encode_map(data, 0, lines, priority, nested_orders)
  return lines
end

return M
