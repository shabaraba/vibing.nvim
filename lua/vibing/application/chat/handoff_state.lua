---@class Vibing.Application.Chat.HandoffState
---引き継ぎ状態（frontmatter の `handoff_state`）の増分更新と、`/recall` への受け渡し。
---
---目的は「AI セッションを細かく捨てても、同じチャットファイルの状態を読んでそのまま作業を
---続けられる」こと。全文を毎回読み直す既存の `/recall`（`vibing-chat-recall` スキル経由）は
---壊さず、状態が存在するときだけこちらに寄せる。
---
---## 保存形式
---
---状態は frontmatter の `handoff_state` ネストマップに置く。各項目はYAMLリテラル
---ブロックスカラーのフィールド（`purpose` / `decisions` / `constraints` / `done` /
---`remaining` / `evidence`）、管理情報は同じマップの `count`（反映済みの交換件数）と
---`hash`（先頭からの累積指紋）。読み書きは既存の `parse` / `serialize` 経路
---（`update_frontmatter`）だけを通す。生成モデルは先頭行 `## handoff-state` 付きの
---見出しつきMarkdownで出力し、保存時に項目へ分割する。見出しが無い／本文が空／
---6節が揃わない応答は不正として捨てる。本文側セクションの `## summary` とは別物で、
---要約の全文再生成に引き継ぎ状態を消させない。
---「交換」とは user メッセージ1通とそれに続く assistant 応答の組で、assistant の無い交換
---（失敗・キャンセルされたターン）は未完了として数えない。
---
---## 増分更新のしかた
---
---ターンが正常終了するたび、前回状態＋前回以降の交換だけを軽量呼び出し（`ai.helpers`、
---ツール無し＝既存の lightweight 呼び出し）に渡して状態を書き直させる。全文要約ではないので
---入力は前回状態と新規交換ぶんだけに収まる。制約・決定の喪失は、プロンプト側で「明示的に
---覆された場合だけ直し、文言をコピーして持ち越す」と固定し、構造側では反映済みマーカーを
---進めない限り同じ交換を再送する（更新に失敗したら次ターンで同じ交換がもう一度渡る）ことで
---二重に防ぐ。状態が前回と同一なら状態は書き換えず、マーカーだけ進める。
---
---## 失敗・競合の扱い
---
---- 更新呼び出しが失敗／エラーを返したら、状態もマーカーも触らない。最後の正常状態が
---  そのまま残り、未反映の交換は次ターン以降に再送される。
---- 生成中にユーザーが状態を手で編集したら、結果を捨ててマーカーを進めない。
---  手編集を「最新」として誤保存しないためのもので、次回の更新は手編集後の本文を土台にする。
---- エラー・キャンセルで終わったターンはその場では更新しない。ただ、その交換は次に成功した
---  ターンの更新では未反映分として渡る（ユーザーの依頼文は目的・制約の根拠になりうるため）。
---  渡す側では判定できないので、プロンプトが「失敗した交換の assistant 主張を実施済みに
---  記録しない」よう固定している。
---- 生成中に次のターンが終わったら、並行する2本目の呼び出しは作らず「続きあり」を覚えておき、
---  完了後に最新分をまとめて1回だけ更新する。ターン送信中に挿入位置がずれうるため、
---  次のターンが走っている間は挿入もしない（マーカーを進めずに後ろ倒しする）。
---- 反映済みマーカーと交換の指紋が食い違う（手で履歴を消した等）場合は、安全側に倒して
---  全交換を未反映として扱う。黙って反映済みにしていたら、その間の作業が引き継ぎから落ちる。
---- 未反映分が予算を超えるときは古い順の連続した範囲だけを畳み、マーカーもその末尾まで
---  しか進めない。落とした分を反映済みにすると二度と現れないため（残りは次回に渡る）。
---- 状態を消してもマーカーだけ残ることがある。その場合は参照先が無いのでマーカーを
---  受け付けず、全交換から作り直す。
---
---## コストと既定値
---
---更新はターンごとに軽量呼び出しを1本使うので、そのままでは全ユーザーに課金が増える。
---既存の「トークンを使う機能は既定で無効」（`automation.limits.resume` 等）の線に沿って
---既定は無効で、`chat.handoff_state.enabled = true` で有効にする。無効のときは何もしない。
local M = {}

local notify = require("vibing.core.utils.notify")

---生成中（軽量呼び出し実行中）のバッファ
---@type table<number, boolean>
local in_flight = {}

---生成中に次のターンの完了が来たバッファ。完了時にまとめてもう1回更新する
---@type table<number, boolean>
local queued = {}

---`/recall` に埋め込んでよい引き継ぎ情報の上限（文字数）。
---
---状態本文＋未反映交換がこれを超えるときは埋め込みを諦めて従来の全文読み直しに落とす。
---巨大な状態を毎回のプロンプトに載せると、引き継ぎで減らしたはずのコストがその1回で戻る
M.MAX_RESUME_CHARS = 100000

---@param text string
---@return string
local function sha256(text)
  if vim.fn.sha256 then
    return vim.fn.sha256(text)
  end
  -- sha256 が無い環境でも同一性判定だけは続けるための退避。永続化される指紋は
  -- 実質 Neovim 上でしか書かれないので、ここは同一実行内の比較用に弱くてよい
  local h1, h2 = 5381, 0
  for i = 1, #text do
    local byte = text:byte(i)
    h1 = (h1 * 33 + byte) % 4294967296
    h2 = (h2 * 31 + byte) % 4294967296
  end
  return string.format("%08x%08x", h1, h2)
end

---user 本文から描画ノイズだけを落とす。フェンスの中身は落とさない。
---
---要約用クリーニング（`ChatExcerpt.clean_user`）はフェンス済みブロックを丸ごと捨てる。
---要約ではコードはノイズだが、引き継ぎではユーザーがフェンスに書いた条件・依頼文こそが
---制約であり得る（「```\nNEVER_PUSH\n```」のような形で渡された禁止条件が、他に地の文が
---あるだけで更新側から消えていた）。落とすのは HTML コメントと、vibing 自身が挿す
---@file:/Context: 行だけに限る。
---@param content string?
---@return string
local function preserved_user_text(content)
  if not content or content == "" then
    return ""
  end
  local text = content:gsub("<!%-%-.-%-%->", "")
  local lines = {}
  for _, line in ipairs(vim.split(text, "\n", { plain = true })) do
    local trimmed = vim.trim(line)
    if not trimmed:match("^@file:") and not trimmed:match("^Context:") then
      lines[#lines + 1] = line
    end
  end
  return vim.trim(table.concat(lines, "\n"))
end

---1通をプロンプト／指紋用の本文にする。assistant はツール実況を落とす要約側クリーニングでよく、
---user はフェンス保持版を使う。クリーニングで全部消える場合は生本文に落とす。
---@param message {role: string, content: string}
---@return string
local function prepared_text(message)
  local text
  if message.role == "user" then
    text = preserved_user_text(message.content)
  else
    local ChatExcerpt = require("vibing.core.utils.chat_excerpt")
    text = ChatExcerpt.clean(message.content)
    -- クリーニングは `**Error:**` 行を落とすが、引き継ぎではその行こそが
    -- 「このターンは失敗した」信号になる。残っていると完了した作業として記録されかねない。
    -- 落とされた失敗マーカーだけを本文末尾に付け戻す
    local markers = {}
    for _, line in ipairs(vim.split(message.content or "", "\n", { plain = true })) do
      local trimmed = vim.trim(line)
      if
        (trimmed:match("^%*%*Error:%*%*") or trimmed:match("^%*%*Session Timeout:%*%*"))
        and not text:find(trimmed, 1, true)
      then
        markers[#markers + 1] = trimmed
      end
    end
    if #markers > 0 then
      text = text .. "\n\n" .. table.concat(markers, "\n")
    end
  end
  if vim.trim(text) == "" then
    text = message.content or ""
  end
  return text
end

---会話を「user 1通＋続く assistant 応答」の交換に分ける。
---
---assistant の無い交換（失敗・キャンセルで応答が描かれなかったターン）は未完了なので落とす。
---落とした交換は、その後の交換が来ても数に含まれない — 指紋の位置がずれることはない。
---@param conversation {role: string, content: string}[]
---@return {role: string, content: string}[][] exchanges
function M._exchanges(conversation)
  local exchanges = {}
  local current = nil

  local function flush()
    if current and #current > 0 and current[#current].role == "assistant" then
      exchanges[#exchanges + 1] = current
    end
    current = nil
  end

  for _, message in ipairs(conversation or {}) do
    if message.role == "user" then
      flush()
      current = { message }
    elseif message.role == "assistant" then
      current = current or {}
      current[#current + 1] = message
    end
  end
  flush()

  return exchanges
end

---交換1件分の指紋。描画ノイズを落とした本文から作るので、ツール実況の有無でずれない。
---@param exchange {role: string, content: string}[]
---@return string
function M._fingerprint(exchange)
  local parts = {}
  for _, message in ipairs(exchange) do
    parts[#parts + 1] = message.role .. "\n" .. prepared_text(message)
  end
  return sha256(table.concat(parts, "\n"))
end

---先頭から count 件までの累積指紋（各交換の指紋の連結の指紋）。
---
---最終交換だけの指紋だと、途中の交換を手で直しても（末尾が同じなら）反映済みと誤判定し、
---直された内容が状態にも再開payloadにも二度と入らない。累積にすれば履歴のどこを直しても
---不一致になって全件再送される。旧形式のマーカーは不一致として扱われ、次回更新で回復する。
---@param exchanges {role: string, content: string}[][]
---@param count integer
---@return string
function M._prefix_fingerprint(exchanges, count)
  local parts = {}
  for i = 1, count do
    parts[#parts + 1] = M._fingerprint(exchanges[i])
  end
  return sha256(table.concat(parts, "\n"))
end

---frontmatter のマーカーから「どこまで反映済みか」を求める。
---
---件数だけ見ると履歴の手編集（削除・差し替え）で黙って取りこぼす。先頭からの累積指紋が
---マーカーと一致する場合だけ反映済みとし、食い違えば全部未反映として扱う（安全側）。
---@param frontmatter table
---@param exchanges {role: string, content: string}[][]
---@return integer upto 反映済みの交換件数
function M._reflected_upto(frontmatter, exchanges)
  local marker = type(frontmatter.handoff_state) == "table" and frontmatter.handoff_state or {}
  local count = math.floor(tonumber(marker.count) or 0)
  local hash = marker.hash

  if count == 0 and hash == nil then
    return 0
  end
  if
    count >= 1
    and count <= #exchanges
    and type(hash) == "string"
    and M._prefix_fingerprint(exchanges, count) == hash
  then
    return count
  end
  return 0
end

---assistant の返答が無かった user メッセージ（失敗・キャンセル・未送信で終わった依頼）。
---
---完了交換のフィルタでは落ちるが、再開する側にとっては「頼まれて未着手だった作業」そのもの。
---状態の更新には入れない（完了扱いにさせないため）が、`/recall` のpayloadには別枠で渡す。
---@param conversation {role: string, content: string}[]
---@return {role: string, content: string}[] messages
function M._unanswered_users(conversation)
  local out = {}
  local current = nil

  local function flush()
    if current and #current > 0 and current[1].role == "user" and current[#current].role ~= "assistant" then
      out[#out + 1] = current[1]
    end
    current = nil
  end

  for _, message in ipairs(conversation or {}) do
    if message.role == "user" then
      flush()
      current = { message }
    elseif message.role == "assistant" then
      current = current or {}
      current[#current + 1] = message
    end
  end
  flush()

  return out
end

---@param exchanges {role: string, content: string}[][]
---@param first integer 1-indexed
---@return {role: string, content: string}[] messages
local function flatten(exchanges, first)
  local messages = {}
  for i = first, #exchanges do
    for _, message in ipairs(exchanges[i]) do
      messages[#messages + 1] = message
    end
  end
  return messages
end

---メッセージ列を予算内（1通あたり・全体・件数）に整えた本文列にする。
---予算と上限は要約と同じ値を使い、中略の形も要約側の定義を共有する。
---@param messages {role: string, content: string}[]
---@return {role: string, content: string}[] prepared
local function prepare_messages(messages)
  local UseCase = require("vibing.application.chat.use_case")
  local prepared = {}
  for _, message in ipairs(messages or {}) do
    local text = prepared_text(message)
    if vim.trim(text) ~= "" then
      prepared[#prepared + 1] = {
        role = message.role,
        content = UseCase._elide_middle(text, UseCase.MAX_MESSAGE_CHARS),
      }
    end
  end
  return prepared
end

---新しい側から予算いっぱいに選ぶ（要約の選び方と同じ）。
---@param prepared {role: string, content: string}[]
---@return {role: string, content: string}[] selected
---@return boolean omitted
local function select_newest(prepared)
  local UseCase = require("vibing.application.chat.use_case")
  if #prepared == 0 then
    return {}, false
  end

  local selected = {}
  local budget = UseCase.MAX_TOTAL_CHARS
  for i = #prepared, 1, -1 do
    if #selected >= UseCase.MAX_MESSAGES_FOR_SUMMARY then
      break
    end
    local cost = vim.fn.strchars(prepared[i].content)
    if budget - cost < 0 and #selected > 0 then
      break
    end
    budget = budget - cost
    table.insert(selected, 1, prepared[i])
  end

  local omitted = #selected < #prepared
  if omitted and selected[1] ~= prepared[1] then
    table.insert(selected, 1, prepared[1])
  end
  return selected, omitted
end

---選んだメッセージ列を `<message>` 形式に整形する。
---@param selected {role: string, content: string}[]
---@return string text
local function format_selected(selected, omitted)
  local UseCase = require("vibing.application.chat.use_case")
  local parts = {}
  for i, message in ipairs(selected) do
    if omitted and i == 2 then
      parts[#parts + 1] = UseCase.OMISSION_MARKER
    end
    parts[#parts + 1] = string.format('<message role="%s">\n%s\n</message>', message.role, message.content)
  end
  if omitted and #selected < 2 then
    parts[#parts + 1] = UseCase.OMISSION_MARKER
  end
  return table.concat(parts, "\n")
end

---交換の山をプロンプト用に整形する。要約と同じ上限（1通・全体・件数）で中略する。
---@param messages {role: string, content: string}[]
---@return string text
---@return boolean omitted 予算で落としたメッセージがあるか
function M._format_messages(messages)
  local selected, omitted = select_newest(prepare_messages(messages))
  return format_selected(selected, omitted), omitted
end

---更新用に、未反映の先頭から予算内の連続した交換だけを選ぶ。
---
---予算を超える未反映分があるときに全体を渡して落とした分まで反映済みにすると、その分が
---状態にも再送にも二度と現れない。ここでは古い順に連続した範囲だけを1バッチとし、
---マーカーはその範囲の末尾までしか進めない。残りは次回の更新で畳まれる。
---@param exchanges {role: string, content: string}[][]
---@param first integer 1-indexed（未反映の先頭）
---@return {role: string, content: string}[] messages
---@return integer included このバッチに含めた交換件数
function M._select_batch(exchanges, first)
  local UseCase = require("vibing.application.chat.use_case")
  local messages = {}
  local included = 0
  local used_messages = 0
  local used_chars = 0

  for i = first, #exchanges do
    local prepared = prepare_messages(exchanges[i])
    local cost = 0
    for _, message in ipairs(prepared) do
      cost = cost + vim.fn.strchars(message.content)
    end
    if
      included > 0
      and (used_messages + #prepared > UseCase.MAX_MESSAGES_FOR_SUMMARY or used_chars + cost > UseCase.MAX_TOTAL_CHARS)
    then
      break
    end
    for _, message in ipairs(prepared) do
      messages[#messages + 1] = message
    end
    used_messages = used_messages + #prepared
    used_chars = used_chars + cost
    included = included + 1
  end

  return messages, included
end

---@param previous string? 前回の状態本文（見出しなし）。無ければ初回
---@param formatted string 整形済みの交換
---@return string|nil prompt
---@return string|nil err
local function build_prompt_with(previous, formatted)
  local PromptLoader = require("vibing.core.utils.prompt_loader")
  return PromptLoader.load("chat_handoff_state", {
    previous_state = previous or "(なし — 初回の交換です)",
    -- `<new_exchange>` のタグ自体はテンプレート側が付けるので、ここには中身だけを渡す
    new_exchange = formatted,
  })
end

---@param previous string? 前回の状態本文（見出しなし）。無ければ初回
---@param messages {role: string, content: string}[]
---@return string|nil prompt
---@return string|nil err
function M._build_prompt(previous, messages)
  local formatted = M._format_messages(messages)
  return build_prompt_with(previous, formatted)
end

---@param opts {config?: table, adapter?: table}?
---@return table|nil config
local function resolve_config(opts)
  if opts and opts.config then
    return opts.config
  end
  local ok, vibing = pcall(require, "vibing")
  if ok and vibing and vibing.get_config then
    local ok_config, config = pcall(vibing.get_config)
    if ok_config then
      return config
    end
  end
  return nil
end

---@param opts {config?: table, adapter?: table}?
---@return boolean enabled
local function is_enabled(opts)
  local config = resolve_config(opts)
  return config ~= nil and vim.tbl_get(config, "chat", "handoff_state", "enabled") == true
end

---@param opts {config?: table, adapter?: table}?
---@return table|nil adapter
local function resolve_adapter(opts)
  if opts and opts.adapter then
    return opts.adapter
  end
  local ok, vibing = pcall(require, "vibing")
  if ok and vibing and vibing.get_helper_adapter then
    local ok_adapter, adapter = pcall(vibing.get_helper_adapter)
    if ok_adapter then
      return adapter
    end
  end
  return nil
end

---@param chat_buffer table
---@return table frontmatter
local function read_frontmatter(chat_buffer)
  local ok, frontmatter = pcall(function()
    return chat_buffer:parse_frontmatter()
  end)
  if ok and type(frontmatter) == "table" then
    return frontmatter
  end
  return {}
end

---状態の6項目と、frontmatter上のフィールド名・見出しの対応。
---保存形はネストマップ `handoff_state: {purpose, decisions, constraints, done, remaining, evidence, count, hash}`。
---モデルの入出力は今まで通り見出しつきMarkdownで、保存時にここで分割し、読み戻すときに再結合する。
local SECTION_FIELDS = {
  { key = "purpose", heading = "目的・完了条件" },
  { key = "decisions", heading = "決定と理由／却下案" },
  { key = "constraints", heading = "有効な制約と承認範囲" },
  { key = "done", heading = "実施・検証済み事項" },
  { key = "remaining", heading = "未完了・不確実性と次の作業" },
  { key = "evidence", heading = "根拠" },
}

---@param chat_buffer table
---@return table handoff_state マップ（無ければ空テーブル）
local function read_state_map(chat_buffer)
  local value = read_frontmatter(chat_buffer).handoff_state
  if type(value) ~= "table" then
    return {}
  end
  return value
end

---ネストマップから見出しつき本文を再結合する。全フィールドが空なら nil。
---@param map table
---@return string?
local function reassemble_state(map)
  local parts = {}
  local any = false
  for _, section in ipairs(SECTION_FIELDS) do
    local value = map[section.key]
    local text = type(value) == "string" and vim.trim(value) or ""
    if text ~= "" then
      any = true
    else
      text = "- なし"
    end
    parts[#parts + 1] = "### " .. section.heading .. "\n\n" .. text
  end
  if not any then
    return nil
  end
  return table.concat(parts, "\n\n")
end

---frontmatter から状態本文（見出しつきで再結合した形）を読む。無ければ nil。
---@param chat_buffer table
---@return string?
local function read_state(chat_buffer)
  return reassemble_state(read_state_map(chat_buffer))
end

---見出しつき本文を6フィールドへ分割する（`_state_body` の検証を通ったものが対象）。
---@param body string
---@return table<string, string> fields
local function fields_of(body)
  local heading_to_key = {}
  for _, section in ipairs(SECTION_FIELDS) do
    heading_to_key[section.heading] = section.key
  end

  local fields = {}
  local current = nil
  local buf = {}
  local function flush()
    if current then
      fields[current] = vim.trim(table.concat(buf, "\n"))
    end
    buf = {}
  end

  for _, line in ipairs(vim.split(body, "\n", { plain = true })) do
    local heading = vim.trim(line):match("^###%s+(.-)%s*$")
    local key = heading and heading_to_key[heading]
    if key then
      flush()
      current = key
    else
      buf[#buf + 1] = line
    end
  end
  flush()

  return fields
end

M._fields_of = fields_of

---生成結果から保存する本文を取り出す。先頭行の見出しが無い、または本文が空なら nil。
---@param content string?
---@return string?
function M._state_body(content)
  if type(content) ~= "string" then
    return nil
  end

  local lines = vim.split(content, "\n", { plain = true })
  while #lines > 0 and vim.trim(lines[1]) == "" do
    table.remove(lines, 1)
  end
  while #lines > 0 and vim.trim(lines[#lines]) == "" do
    table.remove(lines)
  end
  if #lines == 0 or not lines[1]:lower():match("^##%s*handoff%-state") then
    return nil
  end
  table.remove(lines, 1)
  while #lines > 0 and vim.trim(lines[1]) == "" do
    table.remove(lines, 1)
  end

  local body = vim.trim(table.concat(lines, "\n"))
  if body == "" then
    return nil
  end

  -- 6節が順に揃っていることまで見る。見出しだけ通して中身が無い応答を保存すると、
  -- 直前の正常状態（制約を含む）を壊してマーカーだけ進むことになるため
  local required = {}
  for _, section in ipairs(SECTION_FIELDS) do
    required[#required + 1] = section.heading
  end
  local next_required = 1
  for line in body:gmatch("[^\n]+") do
    local heading = vim.trim(line):match("^###%s+(.-)%s*$")
    if heading == required[next_required] then
      next_required = next_required + 1
      if next_required > #required then
        break
      end
    end
  end
  if next_required <= #required then
    return nil
  end

  return body
end

---@param fields table<string, string>
---@param count integer
---@param prefix_hash string
---@return table
local function merged_handoff(fields, count, prefix_hash)
  local value = {}
  for key, field_value in pairs(fields) do
    value[key] = field_value
  end
  value.count = count
  value.hash = prefix_hash
  return value
end

---書き込み後の frontmatter が走査上限内に収まるか。収まらない本文を書くと、
---次回以降 `buffer_region` が nil になりチャット自体が読めなくなるため、先に弾く。
---@param chat_buffer table
---@param fields table<string, string>
---@param count integer
---@param prefix_hash string
---@return boolean
local function fits_frontmatter(chat_buffer, fields, count, prefix_hash)
  local Frontmatter = require("vibing.infrastructure.storage.frontmatter")
  local Yaml = require("vibing.core.utils.yaml")

  local prospective = {}
  for key, value in pairs(read_frontmatter(chat_buffer)) do
    prospective[key] = value
  end
  prospective.handoff_state = merged_handoff(fields, count, prefix_hash)

  return #Yaml.encode(prospective) + 2 <= Frontmatter.SCAN_CEILING
end

---6項目とマーカー（count/hash）を1回の書き込みでfrontmatterに置く。
---本文とマーカーを別々に書くと、途中で失敗したときに不揃いな組が残るため1回にまとめる。
---update_frontmatter は失敗を例外ではなく false で返す（frontmatter が消えた等）。
---pcall の成否だけ見ると「書けた」ことになり、警告なしに何も残らないため戻り値を見る。
---@param chat_buffer table
---@param fields table<string, string>
---@param count integer
---@param prefix_hash string 先頭から count 件までの累積指紋
---@return boolean
local function write_handoff(chat_buffer, fields, count, prefix_hash)
  local ok, written = pcall(function()
    return chat_buffer:update_frontmatter("handoff_state", merged_handoff(fields, count, prefix_hash), false)
  end)
  return ok and written == true
end

---@param buf number
local function save_buffer(buf)
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  if vim.api.nvim_buf_get_name(buf) == "" then
    return
  end
  local FileManager = require("vibing.presentation.chat.modules.file_manager")
  pcall(FileManager.save_buffer, buf)
end

---生成完了時の後始末。`snapshot` は生成開始時点で読んだ状態本文の指紋。
---@param chat_buffer table
---@param snapshot_hash string
---@param previous string? 生成開始時点の状態本文（変化なし判定用）
---@param target_count integer この更新で反映済みにすべき交換件数
---@param target_hash string target_count までの累積指紋
---@param response table? アダプタの応答
---@param opts {config?: table, adapter?: table}?
local function on_update_response(chat_buffer, snapshot_hash, previous, target_count, target_hash, response, opts)
  local buf = chat_buffer.buf
  in_flight[buf] = nil
  local was_queued = queued[buf] == true
  queued[buf] = nil

  local function retry_queued()
    if was_queued then
      vim.schedule(function()
        M._start_update(chat_buffer, opts)
      end)
    end
  end

  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  if not response or response.error or type(response.content) ~= "string" or vim.trim(response.content) == "" then
    notify.warn("handoff-state update failed; keeping the previous state", "Chat")
    return
  end

  local current = read_state(chat_buffer)
  if sha256(current or "") ~= snapshot_hash then
    notify.warn(
      "handoff-state was edited while updating; keeping your edit (new exchanges fold in on the next turn)",
      "Chat"
    )
    -- 生成中に溜まった後続ターンがあるなら、手編集後の本文を土台にもう1回更新する。
    -- 失敗時と違ってこちらは即座に畳み直してよい（手編集を土台にするだけで、相手はユーザー本人）。
    retry_queued()
    return
  end

  if chat_buffer:is_sending() then
    queued[buf] = true
    return
  end

  local body = M._state_body(response.content)
  if not body then
    notify.warn("handoff-state update returned an invalid format; keeping the previous state", "Chat")
    return
  end

  if previous and body == vim.trim(previous) then
    if not write_handoff(chat_buffer, fields_of(body), target_count, target_hash) then
      notify.warn("could not record the handoff-state progress marker", "Chat")
    end
    -- 本文は変えないがマーカーはバッファ上だけ進んでいる。ここで保存しないと、
    -- ターン終了時の通常保存（マーカー更新の前）で書かれたディスク上のファイルには
    -- 前回のマーカーしか残らず、次回起動時に同じ交換が再送される
    vim.schedule(function()
      save_buffer(buf)
    end)
    retry_queued()
    return
  end

  local fields = fields_of(body)
  if not fits_frontmatter(chat_buffer, fields, target_count, target_hash) then
    notify.warn("handoff-state is too large for the frontmatter; keeping the previous state", "Chat")
    return
  end

  if not write_handoff(chat_buffer, fields, target_count, target_hash) then
    notify.warn("could not write the handoff-state; keeping the previous state", "Chat")
    return
  end

  vim.schedule(function()
    save_buffer(buf)
  end)
  retry_queued()
end

---未反映分の更新を1回始める。生成中・送信中・未反映なしでは何もしない。
---@param chat_buffer table
---@param opts {config?: table, adapter?: table}?
---@return boolean started
function M._start_update(chat_buffer, opts)
  if not chat_buffer or not chat_buffer.buf or not vim.api.nvim_buf_is_valid(chat_buffer.buf) then
    return false
  end

  local buf = chat_buffer.buf
  if in_flight[buf] then
    queued[buf] = true
    return false
  end
  if chat_buffer:is_sending() then
    queued[buf] = true
    return false
  end

  local ok, conversation = pcall(function()
    return chat_buffer:extract_conversation()
  end)
  if not ok or type(conversation) ~= "table" then
    return false
  end

  local exchanges = M._exchanges(conversation)
  local upto = M._reflected_upto(read_frontmatter(chat_buffer), exchanges)

  local previous = read_state(chat_buffer)
  -- 状態が無い（消された）のにマーカーだけ残っていると、参照先のない件数を信じて
  -- 途中の交換を飛ばし、その分を二度と状態に入れられない。状態が無ければ作り直しとして
  -- マーカーを受け付けず、全交換を初回（previous なし）として渡す
  if not previous then
    upto = 0
  end
  if upto >= #exchanges then
    return false
  end

  -- 前回状態はモデル生成（プロンプトで120行上限）だが、手編集で際限なく大きくできる。
  -- 上限を超えた状態を毎ターン土台に載せ続けると、更新コストが状態サイズに比例して膨らむ。
  -- 更新を止めても最後の正常状態はそのまま残るので、手編集で縮めることが回復手段になる
  if previous and vim.fn.strchars(previous) > M.MAX_RESUME_CHARS then
    notify.warn_once(
      "handoff-state-too-large",
      "handoff-state is too large to update; keeping it as edited (shrink the section to resume updates)",
      "Chat"
    )
    return false
  end
  -- 予算を超える未反映分は、古い順の連続した範囲だけをこのバッチに入れる。範囲外を
  -- 反映済みにしないことで、残りは次回の更新でもう一度渡る（黙って消えない）
  local messages, included = M._select_batch(exchanges, upto + 1)
  if included == 0 or #messages == 0 then
    return false
  end

  -- バッチは送信範囲を確定済み。ここで select_newest を再適用すると、先頭の交換が
  -- 単体で予算を超えた場合に途中メッセージが落ち、そのまま反映済みになってしまう。
  -- 整形済みをそのまま渡し、バッチに入れたものは全部送る（先頭交換は丸ごと進める）
  local prompt, err = build_prompt_with(previous, format_selected(messages, false))
  if not prompt then
    notify.warn_once("handoff-state-prompt", "handoff-state prompt failed: " .. tostring(err), "Chat")
    return false
  end

  local adapter = resolve_adapter(opts)
  if not adapter then
    notify.warn_once("handoff-state-adapter", "no helper adapter for handoff-state update", "Chat")
    return false
  end

  local snapshot_hash = sha256(previous or "")
  local target_count = upto + included
  local target_hash = M._prefix_fingerprint(exchanges, target_count)

  in_flight[buf] = true
  -- この生成が「続きあり」を取り込んだ分。残しておくと完了時の再試行が空振りする
  queued[buf] = nil
  local ok_stream, stream_err = pcall(function()
    adapter:stream(prompt, { lightweight = true }, function(_) end, function(response)
      on_update_response(chat_buffer, snapshot_hash, previous, target_count, target_hash, response, opts)
    end)
  end)
  if not ok_stream then
    in_flight[buf] = nil
    queued[buf] = nil
    notify.warn("handoff-state update failed to start: " .. tostring(stream_err), "Chat")
    return false
  end
  return true
end

---ターン正常終了時の入口（`send_message` の完了コールバックから呼ばれる）。
---
---無効設定時は即座に何もしない。生成中なら「続きあり」だけ記録して並行させない。
---@param chat_buffer table
---@param opts {config?: table, adapter?: table}?
---@return boolean handled 処理した（または生成中に積んだ）か
function M.after_turn_completed(chat_buffer, opts)
  if not chat_buffer or not chat_buffer.buf or not vim.api.nvim_buf_is_valid(chat_buffer.buf) then
    return false
  end
  if not is_enabled(opts) then
    return false
  end
  if in_flight[chat_buffer.buf] then
    queued[chat_buffer.buf] = true
    return true
  end
  return M._start_update(chat_buffer, opts)
end

---`/recall` 用の引き継ぎ文。状態が無い／大きすぎるときは nil（従来の全文読み直しに落とす）。
---
---状態と未反映交換だけをプロンプトに埋め込み、全文の再読取りをしないよう明示する。
---未反映が上限を超えて中略された場合は、その旨を添える（黙って落とさない）。
---@param chat_buffer table
---@return string|nil prompt
---@return string|nil err 内部_pcall用の理由（テストで使う）
function M._resume_payload(chat_buffer)
  if not chat_buffer or not chat_buffer.buf or not vim.api.nvim_buf_is_valid(chat_buffer.buf) then
    return nil, "no valid chat buffer"
  end

  local state = read_state(chat_buffer)
  if not state then
    return nil, "no handoff_state in frontmatter"
  end

  local ok, conversation = pcall(function()
    return chat_buffer:extract_conversation()
  end)
  if not ok or type(conversation) ~= "table" then
    return nil, "no conversation"
  end

  local exchanges = M._exchanges(conversation)
  local upto = M._reflected_upto(read_frontmatter(chat_buffer), exchanges)

  local parts = {
    "The AI session was reset for this chat. Resume from the handoff state below instead of "
      .. "re-reading the whole chat buffer: do not fetch the full buffer. The state is the "
      .. "`handoff_state` field in this chat file's frontmatter, kept up to date on each "
      .. "completed turn and editable there by hand.",
    "```markdown",
    "## handoff-state\n\n" .. state,
    "```",
  }

  if upto < #exchanges then
    local formatted, omitted = M._format_messages(flatten(exchanges, upto + 1))
    parts[#parts + 1] = "Exchanges after that state (not yet folded into it):"
    parts[#parts + 1] = formatted
    if omitted then
      parts[#parts + 1] = "(Some older unreflected messages were omitted for size; read only the "
        .. "needed sections of this chat file if the state above leaves a specific gap.)"
    end
  else
    parts[#parts + 1] = "All completed exchanges are already folded into the state above."
  end

  -- 返答の無かった依頼は完了交換に含まれないため、状態に畳まれていない。
  -- ここに含めないと、新セッションはその依頼が存在しない前提で再開する
  local unanswered = M._unanswered_users(conversation)
  if #unanswered > 0 then
    local formatted, omitted = M._format_messages(unanswered)
    parts[#parts + 1] = "Requests that never received a completed reply "
      .. "(failed, cancelled, or not yet answered — not folded into the state above):"
    parts[#parts + 1] = formatted
    if omitted then
      parts[#parts + 1] = "(Some older unanswered requests were omitted for size; "
        .. "read only the needed sections of this chat file if a gap remains.)"
    end
  end

  parts[#parts + 1] = "Then reply with a one-line acknowledgment and resume the work in progress "
    .. "in the same turn: continue only what the state and the conversation already authorize, "
    .. "ask before an outward-facing or hard-to-reverse step the user did not request; before "
    .. "redoing an action with no recorded result, check whether it took effect. "
    .. "Ask if there is no clear next step."

  -- 上限判定は末尾の指示まで含めた完成形に対して行う（判定後に足すと上限を静かに超える）
  local prompt = table.concat(parts, "\n\n")
  if vim.fn.strchars(prompt) > M.MAX_RESUME_CHARS then
    return nil, "handoff-state payload too large"
  end

  return prompt
end

---`/recall` ハンドラから呼ぶ安全な入口。
---@param chat_buffer table
---@return string|nil prompt
function M.resume_payload(chat_buffer)
  local ok, prompt = pcall(M._resume_payload, chat_buffer)
  if not ok then
    return nil
  end
  return prompt
end

return M
