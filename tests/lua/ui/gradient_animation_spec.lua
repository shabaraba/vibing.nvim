-- 承認・質問はターンを開いたまま答えを待つ（#778, #788）。グラデーションがターンの開始〜終了しか
-- 見ていないと、人間の番のあいだも「まだ動いている」表示が流れ続ける。
--
-- tick ごとに書き換えるのは**色だけ**で、行番号の extmark は1行1個を置いたら動かさない（#996）。
-- 以前は毎 tick 全行のマークを消して作り直していたため、その save-position がターン中に一度も
-- sync されない undo ブロックへ溜まり続け、Neovim が 2.1GB まで膨らんだ。`nvim_buf_set_extmark` の
-- 呼び出し回数がそれを見る。
local GradientAnimation = require("vibing.ui.gradient_animation")

local WAITING_COLOR = 0x3fa9f5

---行番号に付いているマークを、行の順に返す
---@param bufnr number
---@return { id: number, line: number, hl: string?, fg: number? }[]
local function number_marks(bufnr)
  local ns = vim.api.nvim_create_namespace("vibing_gradient_" .. bufnr)
  local marks = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, ns, 0, -1, { details = true })) do
    local hl = mark[4].number_hl_group
    marks[#marks + 1] = {
      id = mark[1],
      line = mark[2],
      hl = hl,
      -- グループ名ではなく解決後の色を見る。行ごとに別グループを貼る実装でも、共有グループの
      -- 定義を書き換える実装でも同じ値を返す
      fg = hl and vim.api.nvim_get_hl(0, { name = hl }).fg,
    }
  end
  table.sort(marks, function(a, b)
    return a.line < b.line
  end)
  return marks
end

local function rows(marks)
  local out = {}
  for _, mark in ipairs(marks) do
    out[#out + 1] = mark.line
  end
  return out
end

---`nvim_buf_set_extmark` の呼び出しを数える。
---
---**id では「作り直した」を言えない** — 同じ位置に同じオプションで置き直すと、nvim は空いた id を
---そのまま使う。数えるのが「マークを置いた回数」そのもので、#996 で増えていたのはこれ
---@param fn fun()
---@return number calls
local function count_marks_placed(fn)
  local calls = 0
  local set_extmark = vim.api.nvim_buf_set_extmark
  vim.api.nvim_buf_set_extmark = function(...)
    calls = calls + 1
    return set_extmark(...)
  end
  local ok, err = pcall(fn)
  vim.api.nvim_buf_set_extmark = set_extmark
  assert.is_true(ok, err)
  return calls
end

local function colors(marks)
  local out = {}
  for _, mark in ipairs(marks) do
    out[#out + 1] = mark.fg
  end
  return out
end

local function wait_for(pred)
  assert.is_true(vim.wait(1000, pred, 10), "condition was never met")
end

describe("gradient_animation", function()
  local bufnr

  ---3行のバッファを作り、アニメーションはウィンドウに出ているバッファにしか描かないので表示する
  local function setup(lines, gradient)
    require("vibing.config").setup({
      ui = { gradient = gradient or { enabled = true, interval_ms = 10 } },
    })
    bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(0, bufnr)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines or { "a", "b", "c" })
  end

  before_each(function()
    setup()
  end)

  after_each(function()
    GradientAnimation.stop(bufnr)
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end)

  it("places each line's mark once, not on every tick", function()
    local first_fg
    local calls = count_marks_placed(function()
      GradientAnimation.start(bufnr)
      wait_for(function()
        return #number_marks(bufnr) == 3
      end)
      first_fg = number_marks(bufnr)[1].fg

      -- 数十 tick 待つ。作り直す実装ならここで 3 × tick 数だけ増える
      vim.wait(200, function()
        return false
      end)
    end)

    assert.equals(3, calls)
    -- 正の対照。タイマーが死んでいても上の 3 は成り立つので、色が回ったことを見る
    assert.are_not.equal(first_fg, number_marks(bufnr)[1].fg)
  end)

  it("places only the line that appeared as the reply streams in", function()
    GradientAnimation.start(bufnr)
    wait_for(function()
      return #number_marks(bufnr) == 3
    end)

    local calls = count_marks_placed(function()
      vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { "d" })
      wait_for(function()
        return #number_marks(bufnr) == 4
      end)
    end)

    assert.equals(1, calls)
  end)

  it("puts one mark back on the last line that streaming rewrote", function()
    GradientAnimation.start(bufnr)
    wait_for(function()
      return #number_marks(bufnr) == 3
    end)

    -- ストリーミングと同じ形（末尾の行を書き換える）
    vim.api.nvim_buf_set_lines(bufnr, 2, 3, false, { "c1", "c2" })

    -- 数 tick 待つ。50 tick ごとの塗り直しに助けられていないことを見るため、そこより十分短くする
    vim.wait(100, function()
      return false
    end)

    assert.same({ 0, 1, 2, 3 }, rows(number_marks(bufnr)))
  end)

  it("drops the marks of lines that were removed", function()
    GradientAnimation.start(bufnr)
    wait_for(function()
      return #number_marks(bufnr) == 3
    end)

    vim.api.nvim_buf_set_lines(bufnr, 1, 3, false, {})
    wait_for(function()
      return #number_marks(bufnr) == 1
    end)

    assert.same({ 0 }, rows(number_marks(bufnr)))
  end)

  it("rotates the colour of every line while the marks stay put", function()
    GradientAnimation.start(bufnr)
    wait_for(function()
      return #number_marks(bufnr) == 3
    end)
    local first = colors(number_marks(bufnr))

    wait_for(function()
      local now = colors(number_marks(bufnr))
      return #now == 3 and now[1] ~= first[1]
    end)
    local second = colors(number_marks(bufnr))

    for line = 1, 3 do
      assert.are_not.equal(first[line], second[line])
    end
  end)

  it("does not animate a buffer that no window shows", function()
    local hidden = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(hidden, 0, -1, false, { "a", "b" })

    GradientAnimation.start(hidden)
    vim.wait(100, function()
      return false
    end)

    local ns = vim.api.nvim_create_namespace("vibing_gradient_" .. hidden)
    assert.equals(0, #vim.api.nvim_buf_get_extmarks(hidden, ns, 0, -1, {}))
    assert.is_true(GradientAnimation.is_active(hidden))

    GradientAnimation.stop(hidden)
    vim.api.nvim_buf_delete(hidden, { force = true })
  end)

  it("paints every line number with the waiting colour while a human is being waited for", function()
    local waiting = false
    GradientAnimation.start(bufnr, {
      is_waiting = function()
        return waiting
      end,
    })

    wait_for(function()
      return #number_marks(bufnr) == 3
    end)
    for _, fg in ipairs(colors(number_marks(bufnr))) do
      assert.are_not.equal(WAITING_COLOR, fg)
    end
    assert.is_false(GradientAnimation.is_waiting(bufnr))

    waiting = true
    wait_for(function()
      return GradientAnimation.is_waiting(bufnr)
    end)
    assert.same({ WAITING_COLOR, WAITING_COLOR, WAITING_COLOR }, colors(number_marks(bufnr)))

    -- 答えが出たらターンはまだ続くので、グラデーションに戻る
    waiting = false
    wait_for(function()
      return not GradientAnimation.is_waiting(bufnr)
    end)
    for _, fg in ipairs(colors(number_marks(bufnr))) do
      assert.are_not.equal(WAITING_COLOR, fg)
    end
  end)

  it("colours the waiting state with ui.gradient.waiting_color", function()
    setup({ "a", "b", "c" }, { enabled = true, interval_ms = 10, waiting_color = "#123456" })
    GradientAnimation.start(bufnr, {
      is_waiting = function()
        return true
      end,
    })

    wait_for(function()
      return #number_marks(bufnr) == 3 and colors(number_marks(bufnr))[1] == 0x123456
    end)

    for _, mark in ipairs(number_marks(bufnr)) do
      assert.equals(0x123456, mark.fg)
      assert.is_true(vim.api.nvim_get_hl(0, { name = mark.hl }).bold)
    end
  end)

  it("keeps animating when the waiting predicate throws", function()
    GradientAnimation.start(bufnr, {
      is_waiting = function()
        error("boom")
      end,
    })

    wait_for(function()
      return #number_marks(bufnr) == 3
    end)
    assert.is_false(GradientAnimation.is_waiting(bufnr))
  end)
end)
