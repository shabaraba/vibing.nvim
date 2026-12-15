-- バッファへの書き込みは undo ブロックを閉じない。閉じるのは `u_sync` で、Lua から直接呼ぶ口は
-- 無い（'undolevels' への書き戻しが唯一の公開された合図）。閉じないまま流し続けると、1ターン分の
-- 出力がひとつのエントリになり、'undolevels' では捨てられないので上限が効かない（#996）。
local UndoBlock = require("vibing.core.utils.undo_block")

describe("undo_block.break_block", function()
  local buf

  local function seq_last(bufnr)
    return vim.api.nvim_buf_call(bufnr, function()
      return vim.fn.undotree().seq_last
    end)
  end

  local function write(bufnr, text)
    vim.api.nvim_buf_set_lines(bufnr, -1, -1, false, { text })
  end

  before_each(function()
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_win_set_buf(0, buf)
  end)

  after_each(function()
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end)

  it("makes every write its own undo entry", function()
    for i = 1, 3 do
      write(buf, "line " .. i)
      UndoBlock.break_block(buf)
    end

    assert.equals(3, seq_last(buf))
  end)

  it("splits the block of the buffer it was given, not the current one", function()
    local other = vim.api.nvim_create_buf(true, false)
    write(buf, "chat")
    UndoBlock.break_block(buf)

    -- `other` をカレントにしたまま、`other` のブロックは閉じずに2回書く
    vim.api.nvim_win_set_buf(0, other)
    write(other, "edited")
    write(other, "edited again")
    -- `buf` を閉じたつもりでカレントのブロックを閉じる実装なら、次の書き込みで 2 になる
    UndoBlock.break_block(buf)
    write(other, "edited a third time")

    assert.equals(1, seq_last(other))
    assert.equals(1, seq_last(buf))
    vim.api.nvim_buf_delete(other, { force = true })
  end)

  it("splits the block of a buffer that no window shows", function()
    -- orchestration のワーカーはどのウィンドウにも出ていない
    local hidden = vim.api.nvim_create_buf(true, false)
    write(hidden, "first")
    UndoBlock.break_block(hidden)
    write(hidden, "second")

    assert.equals(2, seq_last(hidden))
    vim.api.nvim_buf_delete(hidden, { force = true })
  end)

  it("adds no undo entry of its own", function()
    write(buf, "line")
    UndoBlock.break_block(buf)
    assert.equals(1, seq_last(buf))

    UndoBlock.break_block(buf)
    UndoBlock.break_block(buf)

    assert.equals(1, seq_last(buf))
  end)

  it("leaves the user's global 'undolevels' alone", function()
    local original = vim.o.undolevels
    vim.o.undolevels = 500
    write(buf, "line")

    UndoBlock.break_block(buf)

    assert.equals(500, vim.o.undolevels)
    vim.o.undolevels = original
  end)

  it("does nothing while undo is disabled", function()
    vim.bo[buf].undolevels = -1
    write(buf, "line")

    UndoBlock.break_block(buf)

    assert.equals(0, seq_last(buf))
  end)

  it("ignores a buffer that is not there", function()
    assert.has_no.errors(function()
      UndoBlock.break_block(999999)
      UndoBlock.break_block(nil)
    end)
  end)
end)
