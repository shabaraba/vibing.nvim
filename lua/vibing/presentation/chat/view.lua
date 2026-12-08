---@class Vibing.Presentation.ChatView
---チャット機能のView層ファサード
---ChatBufferインスタンスの管理とセッションとの紐付けを担当
local M = {}

local ChatBuffer = require("vibing.presentation.chat.buffer")
local FileBuffer = require("vibing.core.utils.file_buffer")
local notify = require("vibing.core.utils.notify")

local function sync_pile_marks(bufnr)
  require("vibing.integrations.pile").sync(bufnr)
end

---現在アクティブなチャットバッファ（:VibingChatで作成）
---@type Vibing.ChatBuffer?
M._current_buffer = nil

---:eで開いたチャットファイルのアタッチ済みバッファ（バッファ番号 → ChatBuffer）
---@type table<number, Vibing.ChatBuffer>
M._attached_buffers = {}

---位置指定が指定されている場合はこのバッファに限ってオーバーライドする。
---ChatBuffer:new はグローバル設定テーブルへの参照をそのまま持つので、`window`テーブルまで
---差し替えないと `:VibingChat back` 1回でユーザーの既定位置が永久にbackになる。
---tbl_deep_extendでは足りない: 空テーブルをベースにすると衝突が起きず、ネストした値は
---参照のまま代入されるので `config.window` は同じテーブルのままになる（実測でConfig.defaults
---まで書き換わった）。nvim_chat_createはワーカーを常にbackで作るため、この漏れは致命的になる
---@param chat_buf Vibing.ChatBuffer
---@param position string?
local function apply_position(chat_buf, position)
  if not position then
    return
  end

  chat_buf.config = vim.tbl_extend("force", {}, chat_buf.config, {
    ui = vim.tbl_extend("force", {}, chat_buf.config.ui, {
      window = vim.tbl_extend("force", {}, chat_buf.config.ui.window, { position = position }),
    }),
  })
end

---そのファイルのバッファが既にあるときの描画。
---
---`ChatBuffer:_create_buffer` は毎回 `nvim_buf_set_name` するので、同じ名前のバッファが
---残っていると `E95: Buffer with this name already exists` で落ちる。踏む経路は
---`:VibingChat <path>` と `:VibingChatSearch` の両方にあり、後者は裏に読み込んだチャットを
---次の検索で選ぶだけで必ず踏む。
---
---**ファイルの中身は読み直さない。** 既に開いているバッファには未保存の編集がありうる。
---**既にChatBufferが付いているなら、その状態には触らない。** 実行中のターンを持っている
---かもしれず、`session` を差し替えるのはそれを黙って奪うこと
---@param bufnr integer
---@param session Vibing.ChatSession
---@param position string?
---@param opts {background?: boolean}?
---@return Vibing.ChatBuffer
function M._render_existing(bufnr, session, position, opts)
  local chat_buf = M.get_chat_buffer(bufnr)

  if not chat_buf then
    chat_buf = M.attach_to_buffer(bufnr, session.file_path)
    chat_buf.session = session
    if session.session_id and session.session_id ~= "" then
      chat_buf.session_id = session.session_id
    end
  end

  apply_position(chat_buf, position)

  if not (opts and opts.background) then
    M._current_buffer = chat_buf
  end

  chat_buf:open()
  M._attached_buffers[bufnr] = chat_buf
  M._apply_chat_buffer_settings(bufnr)

  return chat_buf
end

---セッションをチャットバッファに描画
---@param session Vibing.ChatSession
---@param position? string 位置指定（core/constants/chat.lua の POSITIONS）
---@param opts? {background?: boolean} backgroundはM._current_bufferを更新しない
---@return Vibing.ChatBuffer chat_buf 作成したチャットバッファ
function M.render(session, position, opts)
  local vibing = require("vibing")
  local config = vibing.get_config()

  local existing = FileBuffer.find(session.file_path)
  if existing then
    -- FileBufferはロード済みかどうかを問わず一致させるので、`bufadd`だけされた未ロードの
    -- バッファはここでロードしておく。しないと`ChatBuffer:open`が行数0を「中身なし」と見て
    -- 新規チャットの骨組みで上書きし、その後の保存で実際の会話が消える
    if not vim.api.nvim_buf_is_loaded(existing) then
      vim.fn.bufload(existing)
    end
    return M._render_existing(existing, session, position, opts)
  end

  -- 毎回新規バッファを作成（既存バッファを再利用しない）
  local chat_buf = ChatBuffer:new(config)

  -- M._current_buffer は「ユーザーが最後に開いたチャット」を指すシングルトンで、
  -- :VibingCancel / :VibingToggleChat がカーソルがチャット外にあるときの
  -- フォールバックに使う。nvim_chat_createのワーカーはユーザーが開いたものではないので
  -- ここを奪ってはいけない。奪うと:VibingCancelがユーザーの実行中リクエストではなくワーカーを
  -- 止め、backのワーカーにはウィンドウが無いのでis_open()がfalseになり:VibingToggleChatが
  -- 開いているチャットをトグルせず新しいチャットを作ってしまう。
  -- 検索は_attached_buffers側で足りる（get_chat_buffer）ので、ワーカーが迷子になることはない
  if not (opts and opts.background) then
    M._current_buffer = chat_buf
  end

  -- セッションデータをバッファに反映
  chat_buf.session = session -- セッション全体を保持（後方互換性のため）
  if session.file_path then
    chat_buf.file_path = session.file_path
  end
  -- session_idが有効な値の場合のみ設定（nilや空文字は設定しない）
  if session.session_id and session.session_id ~= "" then
    chat_buf.session_id = session.session_id
  end
  -- NOTE: cwdはfrontmatterのworking_dirから算出されるため、ここでの転送は不要

  apply_position(chat_buf, position)

  chat_buf:open()

  -- 複数チャット同時実行時も認識できるよう、bufnrキーでも追跡する
  -- （M._current_buffer は直近にrenderされたチャットしか指さないシングルトンのため）
  M._attached_buffers[chat_buf.buf] = chat_buf

  -- セッションの内容をバッファに書き込む
  if session.file_path and vim.fn.filereadable(session.file_path) == 1 then
    local content = vim.fn.readfile(session.file_path)
    vim.api.nvim_buf_set_lines(chat_buf.buf, 0, -1, false, content)
    -- NOTE: Diff display now uses patch files stored in .vibing/diffs/
    -- The gd keymap reads patch files directly via PatchFinder and PatchViewer
  end

  -- ファイル内容読み込み後にチャットバッファ設定を適用（wrap設定、補完、autocmdなど）
  -- これによりftpluginによる上書きを防ぐ
  M._apply_chat_buffer_settings(chat_buf.buf)
  sync_pile_marks(chat_buf.buf)

  return chat_buf
end

---チャットウィンドウを閉じる
function M.close()
  if M._current_buffer then
    M._current_buffer:close()
  end
end

-- NOTE: Patch-based diff system
-- Modified Filesセクションの差分表示はpatchファイル方式に移行済み
-- - `.vibing/diffs/<timestamp>_<turn_id>.diff`に保存
-- - `gd`キーマップでPatchViewerを使用して表示
-- - SessionStorage/GitBlobStorage/PreviewDataは不要になった

---チャットウィンドウが開いているか
---@return boolean
function M.is_open()
  return M._current_buffer ~= nil and M._current_buffer:is_open()
end

---現在のバッファがチャットバッファかチェック
---@return boolean
function M.is_current_buffer_chat()
  return M.get_current() ~= nil
end

---Get current chat buffer instance (for current buffer)
---@return Vibing.ChatBuffer?
function M.get_current()
  local current_buf = vim.api.nvim_get_current_buf()

  -- Check attached buffers
  if M._attached_buffers[current_buf] then
    return M._attached_buffers[current_buf]
  end

  -- Check main chat buffer
  if M._current_buffer and M._current_buffer.buf == current_buf then
    return M._current_buffer
  end

  -- Self-heal: the buffer is a chat file (by path or frontmatter) but was never
  -- attached — e.g. the detection autocmd did not fire in time, or a cache went
  -- stale. Attach it on demand so commands work regardless of autocmd timing,
  -- instead of failing with "Not in a vibing chat buffer".
  local file_path = vim.api.nvim_buf_get_name(current_buf)
  if file_path and file_path ~= "" then
    local Frontmatter = require("vibing.infrastructure.storage.frontmatter")
    if Frontmatter.is_vibing_chat_buffer(current_buf) then
      local ok, chat_buf = pcall(M.attach_to_buffer, current_buf, file_path)
      if ok and chat_buf then
        return chat_buf
      end
    end
  end

  return nil
end

---Get ChatBuffer instance for a specific buffer number (public API)
---@param bufnr number Buffer number
---@return Vibing.ChatBuffer?
function M.get_chat_buffer(bufnr)
  -- Check attached buffers
  if M._attached_buffers[bufnr] then
    return M._attached_buffers[bufnr]
  end

  -- Check main chat buffer
  if M._current_buffer and M._current_buffer.buf == bufnr then
    return M._current_buffer
  end

  return nil
end

---既存バッファにアタッチ（:eで開いたファイル用）
---@param bufnr number バッファ番号
---@param file_path string ファイルパス
function M.attach_to_buffer(bufnr, file_path)
  if M._attached_buffers[bufnr] then
    return M._attached_buffers[bufnr]
  end

  local vibing = require("vibing")
  local config = vibing.get_config()

  local chat_buf = ChatBuffer:new(config)
  chat_buf.buf = bufnr
  chat_buf.file_path = file_path

  -- フロントマターからsession_idを読み込み
  local frontmatter = chat_buf:parse_frontmatter()
  local sid = frontmatter.session_id
  if type(sid) == "string" and sid ~= "" and sid ~= "~" then
    chat_buf.session_id = sid
  end

  -- NOTE: Diff display uses patch files in .vibing/diffs/
  -- The gd keymap reads patch files directly via PatchFinder and PatchViewer

  chat_buf:_setup_keymaps()

  -- vibing.nvimチャットファイル用のバッファ設定を適用
  M._apply_chat_buffer_settings(bufnr)

  M._attached_buffers[bufnr] = chat_buf
  sync_pile_marks(bufnr)
  return chat_buf
end

---チャットバッファ用の設定を適用
---ftplugin/vibing.luaから移動した設定
---@param bufnr number バッファ番号
function M._apply_chat_buffer_settings(bufnr)
  -- バッファローカル設定
  -- Set the cache before changing filetype: FileType autocmds can synchronously ask whether this
  -- is a chat buffer (for example render-markdown.nvim integrations).
  vim.b[bufnr].vibing_is_chat_buffer = true
  require("vibing.infrastructure.treesitter").apply_filetype(bufnr)
  vim.bo[bufnr].syntax = "markdown"
  vim.bo[bufnr].commentstring = "<!-- %s -->"
  vim.bo[bufnr].textwidth = 0
  vim.bo[bufnr].formatoptions = "tcqj"

  -- 補完設定（cmpソースのバッファスコープ管理も含め、completion.setup_buffer側の責務）
  local ok_completion, completion = pcall(require, "vibing.application.completion")
  if ok_completion and completion.setup_buffer then
    pcall(completion.setup_buffer, bufnr)
  elseif ok_completion then
    pcall(function()
      vim.bo[bufnr].omnifunc = "v:lua.require('vibing.application.completion').omnifunc"
      vim.bo[bufnr].completeopt = "menu,menuone,noselect"
    end)
  end

  -- `agent:` を書き換えたら `model:` をそのバックエンドの既定へ追従させる
  require("vibing.presentation.chat.modules.agent_model_sync").watch(bufnr)

  -- ウィンドウローカル設定（wrap・fold）の適用
  local ok_ui, ui_utils = pcall(require, "vibing.core.utils.ui")
  if ok_ui then
    -- win=0（カレントウィンドウ）をそのまま渡すと、非同期アタッチ時にbufnrと
    -- 無関係なウィンドウの設定を書き換えてしまうため、bufnrを表示している
    -- 実際のウィンドウを解決してから適用する（表示中のウィンドウがなければ何もしない）
    local function apply_window_config_for_bufnr()
      local winnr = vim.fn.bufwinnr(bufnr)
      if winnr > 0 then
        pcall(ui_utils.apply_window_config, vim.fn.win_getid(winnr), bufnr, true)
      end
    end

    -- 初回適用（force=trueで強制適用、新規作成直後のバッファはまだフロントマターがないため）
    apply_window_config_for_bufnr()

    -- FileTypeでwrap設定を再適用（ftplugin（markdown.vim等）による上書きを防ぐ）
    -- WinEnterはグローバルイベント（init.lua）で処理するため、ここでは不要
    local group = vim.api.nvim_create_augroup("vibing_wrap_" .. bufnr, { clear = true })
    vim.api.nvim_create_autocmd("FileType", {
      group = group,
      buffer = bufnr,
      callback = function()
        apply_window_config_for_bufnr()
        -- Re-apply completion settings to prevent markdown ftplugin from overwriting omnifunc
        local ok_c, completion = pcall(require, "vibing.application.completion")
        if ok_c and completion.setup_buffer then
          pcall(completion.setup_buffer, bufnr)
        end
      end,
      desc = "Apply vibing wrap and completion settings after filetype detection",
    })

    -- BufWritePost: フロントマターが変更された可能性があるためキャッシュをクリア
    vim.api.nvim_create_autocmd("BufWritePost", {
      group = group,
      buffer = bufnr,
      callback = function()
        vim.b[bufnr].vibing_is_chat_buffer = nil
      end,
      desc = "Clear chat buffer cache after write",
    })
  end

  require("vibing.integrations.pile_worktree_groups").sync_later(bufnr)

  -- BufUnloadでのクリーンアップ
  local cleanup_group = vim.api.nvim_create_augroup("vibing_cleanup_" .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd("BufUnload", {
    group = cleanup_group,
    buffer = bufnr,
    callback = function()
      -- **CLIを殺す前に、止めているプロンプトを解放する（#778 の出口3、#788）。** ここで
      -- キャンセルされるプロセスは `pre-tool-use.sh` の中で `.res` を、あるいはMCPツール呼び出しの
      -- 返事を待って止まっている可能性があり、殺したあとのCLIはもう待つのをやめる主体になれない。
      -- 順序の理由は `VimLeavePre`（`vibing/init.lua` の `_shutdown`）とまったく同じで、違うのは
      -- 範囲だけ。バッファが消えることは答えではないので、承認は deny で閉じる。
      --
      -- 承認と質問を1本で解放するのは `pending_prompts` の仕事。ここで投げると後続のキャンセルが
      -- 黙って走らなくなるので、pcall はそちらの中で registry ごとに掛かっている。解放に失敗した
      -- 場合の帰結はフックが自分の締め切りまで空回りすることで、プロセスを取り逃すより軽い
      require("vibing.infrastructure.rpc.pending_prompts").resolve_for_chat(
        bufnr,
        "The chat this %s was asked in went away before it was answered."
      )

      local chat_buffer = M._attached_buffers[bufnr]
        or (M._current_buffer and M._current_buffer.buf == bufnr and M._current_buffer)
      if chat_buffer then
        local adapter = chat_buffer:_get_active_adapter()
        if adapter then
          if chat_buffer._current_process_id then
            adapter:cancel(chat_buffer._current_process_id)
          end
          -- `cancel` reaches a resident CLI process (#777) only while the buffer still remembers
          -- which one it had, and `ChatBuffer:close()` forgets that. This says the thing that is
          -- actually true here — the chat is gone — and lets the adapter decide what it was
          -- holding on its behalf.
          adapter:release_chat(bufnr)
        end
      end
      -- アタッチ済みバッファからクリーンアップ
      M._attached_buffers[bufnr] = nil
    end,
    desc = "Cancel running CLI process on buffer unload",
  })

  -- ウィンドウローカル設定（現在のウィンドウに適用）
  local winnr = vim.fn.bufwinnr(bufnr)
  if winnr > 0 then
    vim.api.nvim_win_call(vim.fn.win_getid(winnr), function()
      vim.wo.conceallevel = 2
      vim.wo.spell = false
    end)
  end
end

---生きているチャットバッファを列挙する
---
---`_attached_buffers` は `render` と `attach_to_buffer` の両方が埋めるので、`back` で作られた
---窓なしのワーカーも入る。`_current_buffer` はそのうちの1つを指すシングルトンにすぎないので、
---「いま何本走っているか」を数えるにはこちらしかない（`application/chat/concurrency`）
---@return table<number, Vibing.ChatBuffer>
function M.list_chat_buffers()
  local buffers = {}
  for bufnr, chat_buf in pairs(M._attached_buffers) do
    if vim.api.nvim_buf_is_valid(bufnr) then
      buffers[bufnr] = chat_buf
    end
  end
  return buffers
end

---アタッチ済みバッファをクリーンアップ
function M.cleanup_attached_buffers()
  for bufnr, _ in pairs(M._attached_buffers) do
    if not vim.api.nvim_buf_is_valid(bufnr) then
      M._attached_buffers[bufnr] = nil
    end
  end
end

return M
