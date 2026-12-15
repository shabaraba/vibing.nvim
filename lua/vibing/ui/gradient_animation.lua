---@class Vibing.GradientAnimation
---グラデーションアニメーション管理
---AI応答中に行番号を虹色グラデーションでアニメーションさせ、実行状態を視覚的にフィードバック
---
---ターンが開いたまま人間の答えを待っている間（承認・AskUserQuestion）は、流れるグラデーションを
---止めて単色（`ui.gradient.waiting_color`）に塗り替える。承認も質問もターンを kill せずに待つ
---ようになった（#778, #788）ので、ターン開始〜終了だけを見て回し続けると「こちらの番」が
---「まだ動いている」と区別できなくなる。
---
---**tick ごとに塗り替えるのは行ではなく色。** 行ごとの extmark は1行1個を置いたら動かさない。
---以前は tick ごとに全行の extmark を消して作り直していたが、その save-position はターン中に
---一度も sync されない undo ブロックへ溜まり続け、12000行×3000tick で Neovim が 2.1GB まで
---膨らんだ（#996）。58個のハイライトグループの fg を回す形なら同じ条件で 13MB で、tick を
---重ねても伸びない。
local M = {}

---@class Vibing.GradientAnimationState
---@field timer table
---@field ns_id number 行に置いた extmark の namespace
---@field colors string[] 行に割り当てる色。グループ i が `((i - 1 + offset) % #colors) + 1` 番目を映す
---@field hl_groups string[] `VibingGradient<bufnr>_<i>`。中身の fg を tick ごとに入れ替える
---@field waiting_color string
---@field original_number boolean アニメーションのために `number` を点けたか
---@field is_waiting? fun(): boolean
---@field offset number
---@field ticks number
---@field dirty_from? number 行が変わった範囲の先頭（0始まり、変更後の座標）
---@field dirty_to? number 同・末尾（この行は含まない）
---@field dirty_all boolean 範囲では表せない崩れ方をした（行の削除・reload）
---@field stopped boolean 止めたあとに届く `on_lines` が自分を外すための印
---@field waiting boolean いま待機色を塗っている
---@field visible boolean いまウィンドウに出ている
---@field applied_offset? number 実際に塗った offset。同じなら塗り直さない
---@field applied_waiting? boolean 同上

---@type table<number, Vibing.GradientAnimationState>
local active_animations = {}

---`ui.gradient.waiting_color` の既定値。既定グラデーション（赤〜黄）と色相が重ならない青
M.DEFAULT_WAITING_COLOR = "#3fa9f5"

---`on_lines` の範囲を union で持つ都合上、1 tick のあいだに前後する変更が重なると取りこぼす。
---全行走査は12000行でも 1ms なので、この間隔で塗り直して保険にする
local REPAINT_EVERY = 50

---Generate gradient colors from start to end and back
---@param start_color string Start color in hex format (e.g. "#cc3300")
---@param end_color string End color in hex format (e.g. "#fffe00")
---@param steps number Number of gradient steps (default: 30)
---@return string[] Array of hex color strings for smooth gradient
local function generate_gradient(start_color, end_color, steps)
  steps = steps or 30

  -- Parse hex colors to RGB
  local function hex_to_rgb(hex)
    hex = hex:gsub("#", "")
    return tonumber(hex:sub(1, 2), 16), tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16)
  end

  -- Convert RGB to hex
  local function rgb_to_hex(r, g, b)
    return string.format("#%02x%02x%02x", math.floor(r), math.floor(g), math.floor(b))
  end

  local r1, g1, b1 = hex_to_rgb(start_color)
  local r2, g2, b2 = hex_to_rgb(end_color)

  local gradient_forward = {}
  for i = 0, steps - 1 do
    local ratio = i / (steps - 1)
    local r = r1 + (r2 - r1) * ratio
    local g = g1 + (g2 - g1) * ratio
    local b = b1 + (b2 - b1) * ratio
    table.insert(gradient_forward, rgb_to_hex(r, g, b))
  end

  -- Create round-trip gradient (forward + backward, avoiding duplicates)
  local gradient_colors = {}
  for i, color in ipairs(gradient_forward) do
    table.insert(gradient_colors, color)
  end
  for i = #gradient_forward - 1, 2, -1 do
    table.insert(gradient_colors, gradient_forward[i])
  end

  return gradient_colors
end

---いまの offset / 待機状態をグループの色に写す
---@param state Vibing.GradientAnimationState
---@param waiting boolean
local function apply_colors(state, waiting)
  if state.applied_waiting == waiting and state.applied_offset == state.offset then
    return
  end

  for i, hl_group in ipairs(state.hl_groups) do
    local color
    if waiting then
      color = state.waiting_color
    else
      -- 行 r は `hl_groups[(r % #colors) + 1]` に固定してある。グループ i が offset ぶん回した色を
      -- 映すので、行 r に出る色は以前と同じ `colors[((r + offset) % #colors) + 1]` になる
      color = state.colors[((i - 1 + state.offset) % #state.colors) + 1]
    end
    vim.api.nvim_set_hl(0, hl_group, { fg = color, bg = "NONE", bold = waiting })
  end

  state.applied_waiting = waiting
  state.applied_offset = state.offset
end

---行に色を固定するマークを置く
---
---置いたマークは動かさない。動かすと save-position が undo ブロックに積まれ、ターンのあいだ
---解放されない（#996）。`right_gravity = false` は、ストリーミングが末尾の行を書き換えるたびに
---その行のマークがバッファの末尾の外へ押し出されるのを、書き換えた行に留めるため
---@param bufnr number
---@param state Vibing.GradientAnimationState
---@param row number 0始まり
local function place_mark(bufnr, state, row)
  vim.api.nvim_buf_set_extmark(bufnr, state.ns_id, row, 0, {
    number_hl_group = state.hl_groups[(row % #state.hl_groups) + 1],
    right_gravity = false,
  })
end

---範囲 [from, to) の行に1行1個のマークを置き直す
---
---変更後の座標で範囲だけを塗る。範囲の外の行は nvim がマークごと動かしているので、触る必要が
---無い。範囲の先頭に潰れた古いマーク（置き換えで寄ったもの）が残るので、先に消してから置く
---@param bufnr number
---@param state Vibing.GradientAnimationState
---@param from number 0始まり
---@param to number この行は含まない
local function repaint_range(bufnr, state, from, to)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  from = math.max(0, math.min(from, line_count))
  to = math.max(from, math.min(to, line_count))

  if to > from then
    vim.api.nvim_buf_clear_namespace(bufnr, state.ns_id, from, to)
  end
  for row = from, to - 1 do
    place_mark(bufnr, state, row)
  end
end

---バッファ全体を1行1個に作り直す
---
---行が消えると、消えた行のマークはまとめて消え、残った行のマークは行と一緒に詰まる。詰まった先で
---重なるので、範囲では追いつけない
---@param bufnr number
---@param state Vibing.GradientAnimationState
local function repaint_all(bufnr, state)
  vim.api.nvim_buf_clear_namespace(bufnr, state.ns_id, 0, -1)
  repaint_range(bufnr, state, 0, vim.api.nvim_buf_line_count(bufnr))
end

---行が変わった範囲を覚える
---
---マークを動かさない方針なので、新しくできた行には色が付かない。`on_lines` が変更範囲を教えて
---くれるので、tick でその範囲だけ塗り直す。記録だけして戻るのは、これが高速コンテキストで
---走るから
---@param bufnr number
---@param state Vibing.GradientAnimationState
local function watch_lines(bufnr, state)
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function(_, _, _, first, last, new_last)
      if state.stopped then
        -- ここで外れる。止めたあとのバッファを毎回叩き続けない
        return true
      end
      if first == nil or last == nil or new_last == nil or last > new_last then
        state.dirty_all = true
      else
        state.dirty_from = math.min(state.dirty_from or first, first)
        state.dirty_to = math.max(state.dirty_to or new_last, new_last)
      end
      return false
    end,
  })
end

---タイマーを止めて状態を捨てる
---@param bufnr number
---@param state Vibing.GradientAnimationState
local function teardown(bufnr, state)
  state.stopped = true
  state.timer:stop()
  state.timer:close()
  active_animations[bufnr] = nil

  if vim.api.nvim_buf_is_valid(bufnr) then
    vim.api.nvim_buf_clear_namespace(bufnr, state.ns_id, 0, -1)

    local win = vim.fn.bufwinid(bufnr)
    if win ~= -1 then
      vim.api.nvim_set_option_value("number", state.original_number, { win = win })
    end
  end

  -- グループはバッファではなくグローバルなので、バッファが消えてもここで消す。消さないと
  -- チャットを開くたびに58個ずつ増える
  for _, hl_group in ipairs(state.hl_groups) do
    pcall(vim.api.nvim_set_hl, 0, hl_group, {})
  end
end

---1 tick 分。行の追随と色の回転を、どちらも変わったときだけ書く
---@param bufnr number
---@param state Vibing.GradientAnimationState
local function tick(bufnr, state)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    teardown(bufnr, state)
    return
  end

  local waiting = false
  if state.is_waiting then
    local ok, result = pcall(state.is_waiting)
    waiting = ok and result == true
  end
  state.waiting = waiting

  -- どのウィンドウにも出ていないなら塗る相手がいない。マークも色も触らず、見えた tick で追いつく。
  -- 裏のタブに開き直しただけのチャットが同じだけバッファとCPUを使い続けるのを防ぐ
  local win = vim.fn.bufwinid(bufnr)
  if win == -1 then
    state.visible = false
    return
  end

  -- 隠れているあいだに開かれたウィンドウでは `number` が落ちている。行番号が無ければ色も見えない
  if not state.visible then
    state.visible = true
    if not vim.api.nvim_get_option_value("number", { win = win }) then
      state.original_number = false
      vim.api.nvim_set_option_value("number", true, { win = win })
    end
  end

  state.ticks = state.ticks + 1
  if state.ticks % REPAINT_EVERY == 0 then
    state.dirty_all = true
  end

  if state.dirty_all then
    repaint_all(bufnr, state)
  elseif state.dirty_from then
    repaint_range(bufnr, state, state.dirty_from, state.dirty_to)
  end
  state.dirty_all = false
  state.dirty_from, state.dirty_to = nil, nil

  -- 待機中は流れを止める。再開したとき止まった位置から続く
  if not waiting then
    state.offset = (state.offset + 1) % #state.colors
  end
  apply_colors(state, waiting)
end

---@class Vibing.GradientAnimationOpts
---@field is_waiting? fun(): boolean ターンが人間の答えを待っているか。tick ごとに問い合わせる

---Start gradient animation for a buffer
---
---待機状態はイベントで受け取らず tick ごとに `is_waiting` へ問い合わせる。承認・質問の出口は
---それぞれ4つずつあり、全部から通知を配線すると1つ漏れた時点で表示が戻らなくなる。
---@param bufnr number Buffer number to animate
---@param opts? Vibing.GradientAnimationOpts
function M.start(bufnr, opts)
  opts = opts or {}
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  -- Stop existing animation if any
  M.stop(bufnr)

  local config = require("vibing.config").get()

  -- Check if gradient animation is enabled
  if
    not config.ui
    or not vim.tbl_get(config, "ui", "gradient")
    or not vim.tbl_get(config, "ui", "gradient", "enabled")
  then
    return
  end

  local gradient = vim.tbl_get(config, "ui", "gradient")
  local colors = generate_gradient(gradient.colors[1], gradient.colors[2], 30)

  -- グループの名前だけ先に決める。中身（fg）は tick ごとに入れ替わる
  local hl_groups = {}
  for i = 1, #colors do
    hl_groups[i] = "VibingGradient" .. bufnr .. "_" .. i
  end

  -- Create namespace for this buffer
  local ns_id = vim.api.nvim_create_namespace("vibing_gradient_" .. bufnr)

  -- Save original number setting
  local win = vim.fn.bufwinid(bufnr)
  local original_number = false
  if win ~= -1 then
    original_number = vim.api.nvim_get_option_value("number", { win = win })
  end

  -- Show line numbers (only if not already enabled)
  if win ~= -1 and not original_number then
    vim.api.nvim_set_option_value("number", true, { win = win })
  end

  local state = {
    timer = vim.loop.new_timer(),
    ns_id = ns_id,
    colors = colors,
    hl_groups = hl_groups,
    waiting_color = gradient.waiting_color or M.DEFAULT_WAITING_COLOR,
    original_number = original_number,
    is_waiting = opts.is_waiting,
    offset = 0,
    ticks = 0,
    dirty_all = true,
    stopped = false,
    waiting = false,
    visible = false,
  }
  active_animations[bufnr] = state
  watch_lines(bufnr, state)

  -- 0ms で1度走らせて、最初の描画にグラデーションを間に合わせる
  state.timer:start(
    0,
    gradient.interval_ms,
    vim.schedule_wrap(function()
      -- 止めたあとに届いた tick と、start() し直して捨てた状態の tick を落とす
      if active_animations[bufnr] ~= state then
        return
      end
      tick(bufnr, state)
    end)
  )
end

---Stop gradient animation for a buffer
---@param bufnr number Buffer number
function M.stop(bufnr)
  local state = active_animations[bufnr]
  if not state then
    return
  end
  teardown(bufnr, state)
end

---Whether the animation is currently showing the waiting-for-human state
---@param bufnr number Buffer number
---@return boolean
function M.is_waiting(bufnr)
  local state = active_animations[bufnr]
  return state ~= nil and state.waiting == true
end

---Check if animation is active for a buffer
---@param bufnr number Buffer number
---@return boolean True if animation is active
function M.is_active(bufnr)
  return active_animations[bufnr] ~= nil
end

---Stop all active animations
function M.stop_all()
  for bufnr, _ in pairs(active_animations) do
    M.stop(bufnr)
  end
end

return M
