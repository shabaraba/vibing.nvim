---@class Vibing.Utils.UndoBlock
---バッファの undo ブロックを閉じる。
---
---**書き込みはブロックを閉じない。** `nvim_buf_set_lines` は変更を積むだけで、区切るのは
---`u_sync` だが Lua から直接呼ぶ口は無い。'undolevels' に値を書き戻すのが唯一の公開された
---合図で、同じ値でも閉じる（`:h undo-close-block`）。閉じないまま流し続けると、1ターン分の
---出力と、そのあと人間が打つ行が同じ1エントリになり、`u` が打ち間違いだけを消せなくなる。
local M = {}

---このバッファの undo ブロックを閉じる（次の変更が新しいエントリになる）
---
---`nvim_buf_call` が要るのは、書き戻すのが `&l:undolevels` だから。バッファローカルな値を
---`vim.bo[]` への代入で書いても閉じるが、それは OptionSet を発火させる — ストリーミング中は
---50ms 間隔で来るので、'undolevels' を眺めているプラグインへ毎秒20回通知が飛ぶ。
---同じ書き戻しを `noautocmd` で行えば、閉じる効果はそのままで通知だけが消える。
---@param bufnr number?
function M.break_block(bufnr)
  if type(bufnr) ~= "number" or not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
    return
  end

  vim.api.nvim_buf_call(bufnr, function()
    vim.cmd("noautocmd let &l:undolevels = &l:undolevels")
  end)
end

return M
