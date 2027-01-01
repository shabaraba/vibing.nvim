---@class Vibing.Application.Chat.HandoffState
---引き継ぎ状態（frontmatter の `handoff_state`）の増分更新と、`/recall` への受け渡し。
---
---目的は「AI セッションを細かく捨てても、同じチャットファイルの状態を読んでそのまま作業を
---続けられる」こと。全文を毎回読み直す既存の `/recall`（`vibing-chat-recall` スキル経由）は
---壊さず、状態が存在するときだけこちらに寄せる。
---
---## 保存形式
---
---状態は frontmatter の `handoff_state` 配列（目的の束の列）に置く。各要素は
---`purpose`（目的文）と `decisions` / `constraints` / `done` / `remaining` の
---リストを持つマップで、根拠は主張する項目の行内に付ける。先頭要素に全体用の
---束（`purpose` は「全体に共通」）を置くこともできる。管理情報は束の外の兄弟キー
---`handoff_state_count`（反映済みの交換件数）と `handoff_state_hash`（先頭からの
---累積指紋）。読み書きは既存の `parse` / `serialize` 経路だけを通し、束とマーカーは
---1回の書き戻しで揃えて書く。生成モデルは先頭行 `## handoff-state` 付きの
---束見出しつきMarkdownで出力し、保存時に束と項目へ分割する。見出しが無い／本文が空／
---未知の見出し・項目順の乱れ・束の無い応答は不正として捨てる。本文側セクションの
---`## summary` とは別物で、要約の全文再生成に引き継ぎ状態を消させない。
---旧形式（6項目のマップに `count` / `hash` を内包）も読み取れる。次回の更新では
---旧6節形式のまま前回状態として渡し、モデルが束形式へ変換して書き直す。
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
  -- 新形式の兄弟キーを優先する。片方だけ欠けた場合も旧形式の内側マーカーへは戻らない
  local has_sibling_marker = frontmatter.handoff_state_count ~= nil or frontmatter.handoff_state_hash ~= nil
  local marker
  if has_sibling_marker then
    marker = frontmatter
  else
    marker = type(frontmatter.handoff_state) == "table" and frontmatter.handoff_state or {}
  end
  local count = math.floor(tonumber(marker.count or marker.handoff_state_count) or 0)
  local hash = marker.hash or marker.handoff_state_hash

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

---全体の束の `purpose` 値。先頭要素だけが取りうる
local GLOBAL_PURPOSE = "全体に共通"

---束の中の項目と、束内の小見出しの対応（この順で読み書きする）。
---根拠は独立した項目ではなく主張する項目の行内に付けるため、ここには無い
local BUNDLE_FIELDS = {
  { key = "decisions", heading = "決定と理由／却下案" },
  { key = "constraints", heading = "有効な制約と承認範囲" },
  { key = "done", heading = "実施・検証済み事項" },
  { key = "remaining", heading = "未完了・不確実性と次の作業" },
}

---旧形式（6項目マップ）の項目と見出しの対応。読み取り専用
local LEGACY_SECTION_FIELDS = {
  { key = "purpose", heading = "目的・完了条件" },
  { key = "decisions", heading = "決定と理由／却下案" },
  { key = "constraints", heading = "有効な制約と承認範囲" },
  { key = "done", heading = "実施・検証済み事項" },
  { key = "remaining", heading = "未完了・不確実性と次の作業" },
  { key = "evidence", heading = "根拠" },
}

---保存済みの項目値を項目文字列のリストへ寄せる。新形式はリストそのもの、
---旧形式と手編集は箇条書き文字列。箇条書きでない行は直前の項目への継続として畳む
---@param value any
---@return string[]
local function items_of(value)
  if type(value) == "table" then
    local items = {}
    for _, item in ipairs(value) do
      if type(item) == "string" and vim.trim(item) ~= "" then
        items[#items + 1] = vim.trim(item)
      elseif type(item) == "number" then
        items[#items + 1] = tostring(item)
      end
    end
    return items
  end
  if type(value) ~= "string" then
    return {}
  end

  local items = {}
  for _, line in ipairs(vim.split(value, "\n", { plain = true })) do
    local bullet = line:match("^%-%s+(.*)$")
    if bullet ~= nil then
      items[#items + 1] = vim.trim(bullet)
    elseif vim.trim(line) == "" then
      if #items > 0 then
        items[#items] = items[#items] .. "\n"
      end
    elseif #items > 0 then
      items[#items] = items[#items] .. "\n" .. line
    else
      items[#items + 1] = vim.trim(line)
    end
  end
  for i, item in ipairs(items) do
    items[i] = vim.trim(item)
  end
  while #items > 0 and items[#items] == "" do
    items[#items] = nil
  end
  return items
end

---@param items string[]
---@return string 箇条書きとしての本文。空なら `- なし` の1行
local function items_text(items)
  if #items == 0 then
    return "- なし"
  end
  local lines = {}
  for _, item in ipairs(items) do
    lines[#lines + 1] = "- " .. item
  end
  return table.concat(lines, "\n")
end

---束の列から見出しつき本文を再結合する。全体の束は決定・制約だけを描き、
---実施・未完は項目があるときだけ描く（空の節で埋めない）
---@param bundles table[]
---@return string?
local function reassemble_bundles(bundles)
  local parts = {}
  local any = false
  for _, bundle in ipairs(bundles) do
    if type(bundle) == "table" then
      local purpose = type(bundle.purpose) == "string" and vim.trim(bundle.purpose) or ""
      local is_global = purpose == GLOBAL_PURPOSE
      local heading = is_global and "### 全体" or "### 目的: " .. (purpose ~= "" and purpose or "（目的未記入）")
      local bundle_parts = { heading }
      for _, field in ipairs(BUNDLE_FIELDS) do
        local items = items_of(bundle[field.key])
        local render = not is_global or field.key == "decisions" or field.key == "constraints" or #items > 0
        if render then
          if #items > 0 then
            any = true
          end
          bundle_parts[#bundle_parts + 1] = "#### " .. field.heading .. "\n\n" .. items_text(items)
        end
      end
      if purpose ~= "" then
        any = true
      end
      parts[#parts + 1] = table.concat(bundle_parts, "\n\n")
    end
  end
  if not any then
    return nil
  end
  return table.concat(parts, "\n\n")
end

---旧形式のマップから見出しつき本文を再結合する。全フィールドが空なら nil
---@param map table
---@return string?
local function reassemble_legacy(map)
  local parts = {}
  local any = false
  for _, section in ipairs(LEGACY_SECTION_FIELDS) do
    local value = map[section.key]
    local text = ""
    if type(value) == "string" then
      text = vim.trim(value)
    elseif type(value) == "table" then
      text = items_text(items_of(value))
      if #items_of(value) == 0 then
        text = ""
      end
    end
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
---新形式（束の配列）と旧形式（6項目マップ）の両方を読む
---@param chat_buffer table
---@return string?
local function read_state(chat_buffer)
  local value = read_frontmatter(chat_buffer).handoff_state
  if type(value) ~= "table" then
    return nil
  end
  if #value > 0 then
    return reassemble_bundles(value)
  end
  return reassemble_legacy(value)
end

---見出しつき本文を束の列へ分割する（`_state_body` の検証を通ったものが対象）。
---束見出し・小見出しの順序や未知の見出しがあれば nil。項目は箇条書きの行ごとに分け、
---継続行は直前の項目へ畳む。空になった項目節は束から落とす
---@param body string
---@return table[]? bundles
local function bundles_of(body)
  local heading_to_index = {}
  for index, field in ipairs(BUNDLE_FIELDS) do
    heading_to_index[field.heading] = index
  end

  local bundles = {}
  local seen_purposes = {}
  local current = nil
  local current_key = nil
  local last_index = 0

  local function finish_bundle()
    if current then
      for _, field in ipairs(BUNDLE_FIELDS) do
        local items = current[field.key]
        if items then
          for i, item in ipairs(items) do
            items[i] = vim.trim(item)
          end
          while #items > 0 and items[#items] == "" do
            items[#items] = nil
          end
          if #items == 0 then
            current[field.key] = nil
          end
        end
      end
      current._sections_seen = nil
    end
  end

  for _, line in ipairs(vim.split(body, "\n", { plain = true })) do
    if line:match("^##%s") then
      return nil
    end

    local trimmed = vim.trim(line)
    local bundle_heading = trimmed:match("^###%s+(.-)%s*$")
    if bundle_heading then
      if current and current._sections_seen == 0 then
        return nil
      end
      finish_bundle()
      local purpose
      if bundle_heading == "全体" then
        if #bundles > 0 then
          return nil
        end
        purpose = GLOBAL_PURPOSE
      else
        purpose = bundle_heading:match("^目的[:：]%s*(.+)$")
        if not purpose or vim.trim(purpose) == "" then
          return nil
        end
        purpose = vim.trim(purpose)
      end
      if seen_purposes[purpose] then
        return nil
      end
      seen_purposes[purpose] = true
      current = { purpose = purpose, _sections_seen = 0 }
      bundles[#bundles + 1] = current
      current_key = nil
      last_index = 0
      goto continue
    end

    local field_heading = trimmed:match("^####%s+(.-)%s*$")
    if field_heading then
      local index = heading_to_index[field_heading]
      if not current or not index or index <= last_index then
        return nil
      end
      last_index = index
      current._sections_seen = current._sections_seen + 1
      current_key = BUNDLE_FIELDS[index].key
      current[current_key] = {}
      goto continue
    end

    if trimmed ~= "" then
      if not current or not current_key then
        return nil
      end
      local items = current[current_key]
      local bullet = line:match("^%-%s+(.*)$")
      if bullet ~= nil then
        items[#items + 1] = vim.trim(bullet)
      elseif #items > 0 then
        items[#items] = items[#items] .. "\n" .. line
      else
        items[#items + 1] = vim.trim(line)
      end
    elseif current and current_key then
      local items = current[current_key]
      if #items > 0 then
        items[#items] = items[#items] .. "\n"
      end
    end

    ::continue::
  end

  finish_bundle()
  if #bundles == 0 then
    return nil
  end
  for _, bundle in ipairs(bundles) do
    local any_item = false
    for _, field in ipairs(BUNDLE_FIELDS) do
      if bundle[field.key] and #bundle[field.key] > 0 then
        any_item = true
      end
    end
    if not any_item then
      return nil
    end
  end
  return bundles
end

M._bundles_of = bundles_of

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

  -- 束として読めることまで見る。見出しだけ通して中身が無い応答を保存すると、
  -- 直前の正常状態（制約を含む）を壊してマーカーだけ進むことになるため
  if not bundles_of(body) then
    return nil
  end

  return body
end

---書き込み後の frontmatter が走査上限内に収まるか。収まらない本文を書くと、
---次回以降 `buffer_region` が nil になりチャット自体が読めなくなるため、先に弾く。
---@param chat_buffer table
---@param bundles table[]
---@param count integer
---@param prefix_hash string
---@return boolean
local function fits_frontmatter(chat_buffer, bundles, count, prefix_hash)
  local Frontmatter = require("vibing.infrastructure.storage.frontmatter")
  local Yaml = require("vibing.core.utils.yaml")

  local prospective = {}
  for key, value in pairs(read_frontmatter(chat_buffer)) do
    prospective[key] = value
  end
  prospective.handoff_state = bundles
  prospective.handoff_state_count = count
  prospective.handoff_state_hash = prefix_hash

  return #Yaml.encode(prospective) + 2 <= Frontmatter.SCAN_CEILING
end

---束とマーカー（count/hash の兄弟キー）を1回の書き戻しでfrontmatterに置く。
---別々に書くと、途中で失敗したときに不揃いな組が残るため1回にまとめる。
---書き戻しは失敗を例外ではなく false で返す（frontmatter が消えた等）。
---pcall の成否だけ見ると「書けた」ことになり、警告なしに何も残らないため戻り値を見る。
---@param chat_buffer table
---@param bundles table[]
---@param count integer
---@param prefix_hash string 先頭から count 件までの累積指紋
---@return boolean
local function write_handoff(chat_buffer, bundles, count, prefix_hash)
  local ok, written = pcall(function()
    return chat_buffer:update_frontmatter_fields({
      handoff_state = bundles,
      handoff_state_count = count,
      handoff_state_hash = prefix_hash,
    }, false)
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
    if not write_handoff(chat_buffer, bundles_of(body), target_count, target_hash) then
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

  local bundles = bundles_of(body)
  if not bundles or not fits_frontmatter(chat_buffer, bundles, target_count, target_hash) then
    notify.warn("handoff-state is too large for the frontmatter; keeping the previous state", "Chat")
    return
  end

  if not write_handoff(chat_buffer, bundles, target_count, target_hash) then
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
