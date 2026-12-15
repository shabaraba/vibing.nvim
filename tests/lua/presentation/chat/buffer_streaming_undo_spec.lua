-- ストリーミングの書き込みは undo ブロックを閉じないので、そのまま流し続けると1ターン分の出力が
-- ひとつのエントリになる。'undolevels' では捨てられないため上限が効かず、しかもターンのあとに
-- 人間が入力欄へ打った行がそこへ連結され、`u` が打ち間違いだけを消せなくなる（#996）。
--
-- 閉じているのは `_flush_chunks`（書いた直後）と `add_user_section`（入力欄を描いた直後）の2箇所。
describe("ChatBuffer undo block", function()
  local ChatBuffer = require("vibing.presentation.chat.buffer")
  local buf

  ---`_flush_chunks` / `add_user_section` に要る分だけのインスタンス。`ChatBuffer:new()` は
  ---window_manager と file_manager を要求するので通さない
  local function make_buffer()
    return setmetatable({
      buf = buf,
      win = nil,
      _chunk_parts = {},
      _pending_choices = nil,
      _pending_approvals = nil,
      _pending_user_text = nil,
      _pending_user_section = nil,
      _pending_model_approvals = nil,
      _prompts_rendered_unsent = false,
    }, { __index = ChatBuffer })
  end

  local function seq_last()
    return vim.api.nvim_buf_call(buf, function()
      return vim.fn.undotree().seq_last
    end)
  end

  local function lines()
    return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  local function contains(needle)
    return vim.tbl_contains(lines(), needle)
  end

  before_each(function()
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_win_set_buf(0, buf)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "", "## Assistant", "" })
  end)

  after_each(function()
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end)

  it("makes every flushed chunk its own undo entry", function()
    local chat = make_buffer()
    for i = 1, 3 do
      chat._chunk_parts = { "chunk " .. i .. "\n" }
      chat:_flush_chunks()
    end

    assert.equals(3, seq_last())
  end)

  it("writes nothing and opens nothing when there is no chunk", function()
    local chat = make_buffer()
    chat._chunk_parts = { "first\n" }
    chat:_flush_chunks()
    local before = seq_last()

    chat:_flush_chunks()
    chat:_flush_chunks()

    assert.equals(before, seq_last())
  end)

  it("leaves the human's next keystrokes in their own undo entry", function()
    local chat = make_buffer()
    chat._chunk_parts = { "the reply\n" }
    chat:_flush_chunks()

    chat:add_user_section()
    local before_typing = lines()
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "my next prompt" })

    vim.api.nvim_buf_call(buf, function()
      vim.cmd("undo")
    end)

    -- 打った行だけが消える。入力欄（見出しと空行）も一緒に戻るなら、その時点でブロックが
    -- 閉じていない
    assert.same(before_typing, lines())
    assert.is_true(contains("the reply"))
  end)
end)
