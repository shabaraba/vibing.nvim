local Config = require("vibing.config")
local notify = require("vibing.core.utils.notify")

---@class Vibing
---vibing.nvimプラグインのメインモジュール
---設定管理、アダプター初期化、コマンド登録を担当するエントリーポイント
---@field config Vibing.Config プラグイン設定オブジェクト（setup()で初期化）
---@field adapter Vibing.Adapter AIバックエンドアダプター（claude_cli, codex_cli, copilot_cli等）
local M = {}

---現在使用中のアダプターインスタンス
---setup()でconfig.adapterに基づいて初期化される
---@type Vibing.Adapter?
M.adapter = nil

---Neovim終了時の後片付け
---
---`VimLeavePre` のコールバック本体。関数として切り出してあるのは**順序が仕様だから**で、
---インラインのクロージャだと外から確かめる手段が無い。
---
---順序:
---
---1. Neovimが所有する長時間ジョブを止める。終了通知はshutdown中には新しいLLMターンを起こさない
---   （job.managerが抑止する）
---2. **答えを待たせているプロンプトを解放する（#778、#788）。** `.res` を書かないまま消えると
---   フックは自分の締め切りまで空回りしてから一般的な文言で deny し、MCPツール呼び出しの返事を
---   書かないまま消えるとCLIは自分のアイドル上限（claudeで1800秒）まで待つ。3より前でなければ
---   ならない: 殺したあとのCLIは、もう待つのをやめる主体になれない
---3. CLIプロセスを全てキャンセルする
---4. RPCサーバーを止める。2がこれより後だと `.res` のパスを決める `comm_dir` がポートを失う
---
---どの段も pcall で包む。終了処理の途中で1つ投げると、残りが黙って走らなくなる
function M._shutdown()
  local steps = {
    function()
      require("vibing.application.job.manager").shutdown()
    end,
    -- 承認と質問の両方。1段なのは、片方だけ解放する出口を作れないようにするため（#788）
    function()
      require("vibing.infrastructure.rpc.pending_prompts").resolve_all(
        "Neovim exited while this %s was waiting for an answer."
      )
    end,
    function()
      if M.adapter then
        M.adapter:cancel()
      end
    end,
    function()
      if M._helper_adapter then
        M._helper_adapter:cancel()
      end
    end,
    function()
      if
        M.config
        and vim.tbl_get(M.config, "integrations", "nvim")
        and vim.tbl_get(M.config, "integrations", "nvim", "enabled")
      then
        require("vibing.infrastructure.rpc.server").stop()
      end
    end,
  }

  for _, step in ipairs(steps) do
    pcall(step)
  end
end

---vibing.nvimプラグインを初期化
---設定のマージ、アダプター初期化、チャットシステム初期化、リモート制御初期化、ユーザーコマンド登録を実行
---アダプター読み込みに失敗した場合はエラー通知して初期化を中断
---@param opts? Vibing.Config ユーザー設定オブジェクト（nilの場合はデフォルト設定のみ使用）
function M.setup(opts)
  Config.setup(opts)
  M._helper_adapter = nil
  M.config = Config.get()

  -- Projects created by older vibing.nvim versions already have `.vibing/` but not every file a
  -- backend keeps there. Each descriptor backfills its own on setup without creating `.vibing/`
  -- in unrelated directories, and never replaces a file the user already owns.
  for _, def in ipairs(require("vibing.core.constants.agents").list()) do
    local descriptor = require(def.descriptor_module)
    if descriptor.on_setup then
      local ok_setup, setup_error = pcall(descriptor.on_setup, vim.fn.getcwd(), M.config)
      if not ok_setup then
        notify.warn(string.format("Could not initialize %s project files: %s", def.id, tostring(setup_error)))
      end
    end
  end

  -- The small bundled parser isolates each chat section and keeps rendered tool commands out of
  -- Markdown. Its content nodes inject the user's existing markdown / markdown_inline parsers.
  -- If the native parser could not be built, this retains the old whole-buffer Markdown behavior.
  require("vibing.infrastructure.treesitter").setup()

  -- チャットファイル自動検知（.md と .vibing の両方をサポート）
  -- フロントマターに vibing.nvim: true が含まれている場合にアタッチ
  local chat_detect = require("vibing.infrastructure.storage.chat_detect")
  chat_detect.setup()

  -- グローバルなwrap設定管理（ウィンドウ切り替え時に正しいwrap設定を適用）
  local wrap_group = vim.api.nvim_create_augroup("VibingWrapManager", { clear = true })
  vim.api.nvim_create_autocmd("WinEnter", {
    group = wrap_group,
    pattern = "*",
    callback = function()
      local ok_ui, ui_utils = pcall(require, "vibing.core.utils.ui")
      if ok_ui then
        -- 現在のウィンドウとバッファでwrap設定を適用
        -- force=falseでis_chat_buffer()チェックを行う
        pcall(ui_utils.apply_window_config, 0, nil, false)
      end
    end,
    desc = "Apply correct wrap settings when entering any window",
  })

  -- MCP RPCサーバー起動とアダプター初期化はどちらも同期I/Oを伴う
  -- （ポートbindの探索ループ・レジストリファイル書き込み・アダプターの長いrequire連鎖）。
  -- セッション復元で ft=vibing バッファが開くと setup() が起動中に走るため、起動パスから外す。
  -- 同一コールバック内で順に実行するので、RPCサーバーが受信可能になった時点でadapterは必ず存在する。
  -- また後続の vim.schedule(auto_resume.restore 等) より先に登録されるため、実行順も従来通り。
  vim.schedule(function()
    if vim.tbl_get(M.config, "integrations", "nvim") and vim.tbl_get(M.config, "integrations", "nvim", "enabled") then
      local rpc_server = require("vibing.infrastructure.rpc.server")
      local port = rpc_server.start(vim.tbl_get(M.config, "integrations", "nvim", "port"))
      if port > 0 then
        notify.info(string.format("MCP RPC server started on port %d", port))
      end
    end

    local adapter_factory = require("vibing.infrastructure.adapter.factory")
    M.adapter = adapter_factory.create(vim.tbl_get(M.config, "ai", "chat", "agent"), M.config)
  end)

  -- Cleanup stale hook communication directories from previous sessions.
  -- 起動直後に必要な処理ではない（hookが動くのは最初のリクエスト時）ので、/tmp のscanと
  -- 削除を起動パスから外す。
  vim.schedule(function()
    pcall(function()
      require("vibing.infrastructure.adapter.modules.hook_cleanup").cleanup_stale_dirs()
    end)
  end)

  -- 前回クラッシュ・強制終了で残ったリクエストdiffのrefを掃除する。ここで「アクティブな
  -- リクエストは無い」と言えるのは自プロセスについてだけで、同じworktreeを別のNeovimが既に
  -- 開いていることはある。消してよいrefの判断は sweep 側（sweep_refs）が持っているので、
  -- ここは「起動したので声をかける」以上のことはしない。
  -- git呼び出しを2つ伴うので、hook cleanupと同じく起動パスからは外す。
  vim.schedule(function()
    pcall(function()
      require("vibing.core.utils.git_snapshot").sweep(nil)
    end)
  end)

  -- チャット間の完了通知のautocmdを張る（設定に関わらず張る理由は completion_notifier.setup()
  -- のコメント参照）。最初のリクエストまで何も発火しないので、起動パスから外す
  vim.schedule(function()
    pcall(function()
      require("vibing.application.chat.completion_notifier").setup()
    end)
  end)

  vim.schedule(function()
    pcall(function()
      require("vibing.application.project.supervisor").setup()
    end)
  end)

  -- 予約送信の完了待ち受け。予約が無ければ1ターンにつき空振り1回
  vim.schedule(function()
    pcall(function()
      require("vibing.application.chat.reservations").setup()
    end)
  end)

  -- 自動 `/compact` の完了待ち受け。completion_notifier と同じく設定に関わらず張る
  -- （理由は auto_compact.setup() のコメント参照）
  vim.schedule(function()
    pcall(function()
      require("vibing.application.chat.auto_compact").setup()
    end)
  end)

  -- 使用量リミット待ちのチャットのタイマーを張り直す。
  -- 5時間/週次リミットのリセットはNeovimの再起動を跨ぐことが多いため、
  -- .vibing/pending-resume.json から復元する。VimEnter後に遅延させて起動を妨げない。
  vim.schedule(function()
    pcall(function()
      require("vibing.application.chat.auto_resume").restore()
    end)
  end)

  -- 同じ理由で、そのあいだに積まれたままだったチャット間キューも .vibing/message-queue.json
  -- から作り直す。インメモリの pending は上のリセット待ちと同じく Neovim の再起動を跨げない
  vim.schedule(function()
    pcall(function()
      require("vibing.application.chat.message_queue").restore()
    end)
  end)

  -- nvim-dapの停止イベントを購読する。nvim-dapがまだロードされていない可能性があるので
  -- VimEnter後に遅らせる（未インストールならsetup側がfalseを返して何もしない）
  if vim.tbl_get(M.config, "integrations", "dap") and vim.tbl_get(M.config, "integrations", "dap", "enabled") then
    vim.schedule(function()
      pcall(function()
        require("vibing.application.debug.analyze").setup(vim.tbl_get(M.config, "integrations", "dap"))
      end)
    end)
  end

  -- 終了時にクリーンアップ
  local augroup = vim.api.nvim_create_augroup("VibingCleanup", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      M._shutdown()
    end,
  })

  -- チャットコマンド初期化
  require("vibing.application.chat").setup()

  require("vibing.integrations.pile").setup()
  require("vibing.integrations.pile_context").setup()
  require("vibing.integrations.pile_worktree_groups").setup()

  -- カスタムコマンド（.claude/commands/*.md）はここでは読まない。
  -- commands.lua が初回利用時にスキャンする（理由は同ファイルの ensure_custom_loaded 参照）。

  -- コマンド登録
  M._register_commands()

  -- 補完システム初期化（nvim-cmpが利用可能な場合はソースを登録）
  require("vibing.application.completion").setup()
end

---決まった候補から前方一致で選ぶ補完関数を作る
---
---候補の並びは渡す側が持つ（`ChatConstants.POSITIONS` / `ChatConstants.FLAGS`）。ここに
---literalを書くと、controller が受け付ける集合との二重定義になる
---@param candidates string[]|fun(): string[]
---@return fun(arg_lead: string): string[]
local function complete_from(candidates)
  return function(arg_lead)
    local matches = {}
    for _, candidate in ipairs(type(candidates) == "function" and candidates() or candidates) do
      if candidate:find("^" .. vim.pesc(arg_lead)) then
        table.insert(matches, candidate)
      end
    end
    return matches
  end
end

---位置指定を取るコマンド（VibingChat/VibingChatFork/VibingChatHandoff/VibingSubagentChat）の補完候補
local complete_positions = complete_from(function()
  return require("vibing.core.constants.chat").POSITIONS
end)

---プロジェクト固有のClaude Codeプラグインの雛形を作成する
---作成後は`--plugin-dir`の解決結果を捨てて、再起動なしで読み込めるようにする
---@param name string プラグイン名
function M.create_plugin(name)
  local scaffold = require("vibing.infrastructure.plugins.scaffold")
  local path, problem = scaffold.create(name)

  if not path then
    notify.error(problem or "failed to create plugin", "CreatePlugin")
    return
  end

  require("vibing.infrastructure.plugins.plugin_dirs").clear_cache()
  require("vibing.application.completion").clear_cache()

  notify.info(string.format("created %s", path), "CreatePlugin")

  -- 雛形はすでにディスク上にあるので、`:edit`の失敗（壊れたShaDa、autocmdのエラー）で作成を失敗扱いにしない
  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(path .. "/skills/example/SKILL.md"))
  if not ok then
    notify.warn(string.format("could not open the example skill: %s", err), "CreatePlugin")
  end
end

---Neovimユーザーコマンドを登録
---VibingChat, VibingContext等の全コマンドを登録
---チャット操作、コンテキスト管理を含む
function M._register_commands()
  -- チャット関連コマンド
  vim.api.nvim_create_user_command("VibingChat", function(opts)
    require("vibing.presentation.chat.controller").handle_open(opts.args)
  end, {
    nargs = "?",
    desc = "Open Vibing chat with optional position (current|right|left|top|bottom|back) or file",
    complete = function(arg_lead, cmd_line, cursor_pos)
      -- First argument: position or file
      local args = vim.split(cmd_line, "%s+")
      if #args == 2 then
        local matches = complete_positions(arg_lead)
        for _, file in ipairs(vim.fn.getcompletion(arg_lead, "file")) do
          table.insert(matches, file)
        end
        return matches
      end
      return {}
    end,
  })

  vim.api.nvim_create_user_command("VibingToggleChat", function()
    require("vibing.presentation.chat.controller").handle_toggle()
  end, { desc = "Toggle Vibing chat window" })

  vim.api.nvim_create_user_command("VibingDebugAnalyze", function()
    require("vibing.application.debug.analyze").analyze()
  end, { desc = "Ask the agent to analyze the stopped debug session" })

  vim.api.nvim_create_user_command("VibingDebugHelp", function()
    require("vibing.application.debug.analyze").help()
  end, { desc = "Ask the agent what to check next in the stopped debug session" })

  vim.api.nvim_create_user_command("VibingChatFork", function(opts)
    require("vibing.presentation.chat.controller").handle_fork(opts.args)
  end, {
    nargs = "?",
    desc = "Fork current vibing chat with optional position (current|right|left|top|bottom|back)",
    complete = function(arg_lead)
      return complete_positions(arg_lead)
    end,
  })

  vim.api.nvim_create_user_command("VibingChatHandoff", function(opts)
    require("vibing.presentation.chat.controller").handle_handoff(opts.args)
  end, {
    nargs = "?",
    desc = "Summarize this chat and start a new one from that summary (current|right|left|top|bottom|back)",
    complete = function(arg_lead)
      return complete_positions(arg_lead)
    end,
  })

  vim.api.nvim_create_user_command("VibingSubagentChat", function(opts)
    require("vibing.presentation.chat.controller").handle_subagent_chat(opts.args)
  end, {
    nargs = "?",
    desc = "Continue a subagent this chat started, in its own buffer (current|right|left|top|bottom|back)",
    complete = function(arg_lead)
      return complete_positions(arg_lead)
    end,
  })

  -- count = 0 で「カウントを取るが既定は無し」になる。`]u` などに割り当てたとき
  -- 3]u が3セクション先へ飛ぶよう、他の `]`/`[` 系モーションと揃えている。
  vim.api.nvim_create_user_command("VibingChatJumpNextUser", function(opts)
    require("vibing.presentation.chat.controller").handle_jump_user("next", opts.count)
  end, { count = 0, desc = "Jump to the next User section in the chat buffer" })

  vim.api.nvim_create_user_command("VibingChatJumpPrevUser", function(opts)
    require("vibing.presentation.chat.controller").handle_jump_user("prev", opts.count)
  end, { count = 0, desc = "Jump to the previous User section in the chat buffer" })

  vim.api.nvim_create_user_command("VibingSlashCommands", function()
    require("vibing.presentation.chat.controller").show_slash_commands()
  end, { desc = "Show slash command picker" })

  ---@param command string `ChatConstants.FLAGS` のキー
  ---@return fun(arg_lead: string): string[]
  local function complete_flags(command)
    return complete_from(function()
      return require("vibing.core.constants.chat").FLAGS[command]
    end)
  end

  vim.api.nvim_create_user_command("VibingSetFileTitle", function(opts)
    require("vibing.presentation.chat.controller").handle_set_file_title(opts.args)
  end, {
    nargs = "*",
    desc = "Generate AI title and rename chat file (--linked also renames linked chats)",
    complete = complete_flags("set_file_title"),
  })

  vim.api.nvim_create_user_command("VibingSummarize", function(opts)
    require("vibing.presentation.chat.controller").handle_summarize(opts.args)
  end, {
    nargs = "*",
    desc = "Generate and insert summary from chat history (--with-title also renames the file)",
    complete = complete_flags("summarize"),
  })

  vim.api.nvim_create_user_command("VibingDeleteChats", function(opts)
    require("vibing.presentation.chat.deletion_controller").handle_delete_command(opts, M.config.chat)
  end, {
    nargs = "?",
    desc = "Delete chat files (use --unrenamed to delete all unrenamed files)",
    complete = complete_flags("delete_chats"),
  })

  vim.api.nvim_create_user_command("VibingChatSearch", function(opts)
    require("vibing.presentation.chat.search_controller").handle_search_command(opts)
  end, {
    nargs = "*",
    desc = "Search past chats by topic and open the matches (prompts when given no query)",
  })

  vim.api.nvim_create_user_command("VibingSessionSearch", function(opts)
    require("vibing.presentation.chat.search_controller").handle_session_search_command(opts)
  end, {
    nargs = "*",
    desc = "Search past Claude/Codex CLI sessions and resume or hand one off (prompts when given no query)",
  })

  -- mote統合（と :VibingCleanMote / :VibingMoteDir）は削除された。設定を残したまま
  -- アップデートした人がコマンドの消失に戸惑わないよう、代わりに何を見ればよいかを返す
  -- スタブだけ残す。
  for _, removed in ipairs({ "VibingCleanMote", "VibingMoteDir" }) do
    vim.api.nvim_create_user_command(removed, function()
      vim.notify(
        string.format(
          "[vibing] :%s was removed with the mote integration. Diffs now come from a git tree "
            .. "snapshot taken per request, which needs no setup and also catches Bash-driven "
            .. "changes. Use `gd` on a file path in the chat as before.",
          removed
        ),
        vim.log.levels.WARN
      )
    end, { nargs = "?", desc = "Removed: mote integration (see :help vibing-configuration)" })
  end

  -- コンテキスト関連コマンド
  vim.api.nvim_create_user_command("VibingContext", function(opts)
    require("vibing.presentation.context.controller").handle_add(opts)
  end, {
    nargs = "?",
    desc = "Add file or selection to context (or from oil.nvim)",
    complete = "file",
    range = true,
  })

  vim.api.nvim_create_user_command("VibingPileModifiedFiles", function()
    require("vibing.integrations.pile_turn_group").open()
  end, { desc = "Open the files a chat turn modified as a pile.nvim group" })

  vim.api.nvim_create_user_command("VibingClearContext", function()
    require("vibing.presentation.context.controller").handle_clear()
  end, { desc = "Clear Vibing context" })

  -- その他のコマンド
  vim.api.nvim_create_user_command("VibingCancel", function()
    local view = require("vibing.presentation.chat.view")
    -- カレントバッファがチャットバッファなら優先
    local chat_buffer = view.get_current()
    -- カレントバッファがチャット外の場合は直近のチャットバッファを使用
    if not chat_buffer then
      chat_buffer = view._current_buffer
    end
    if chat_buffer then
      -- アダプターを直接叩かない。`cancel_turn` → `cancel_request` には、止めているフックの解放
      -- （permissions.md「すべての出口でブロック中のフックを解放する」）と、止める相手が既に
      -- 回収済みだったときにチャット側のターンを畳む後始末がぶら下がっている
      chat_buffer:cancel_turn()
    elseif M.adapter then
      M.adapter:cancel()
    end
  end, { desc = "Cancel current Vibing request" })

  -- 予約送信。対象はカレントのチャットバッファだけ: 応答中のチャットは複数ありうるので、
  -- `:VibingCancel` のような「直近のチャット」へのフォールバックは別のチャットに予約を積みうる
  vim.api.nvim_create_user_command("VibingReserve", function(opts)
    local chat_buffer = require("vibing.presentation.chat.view").get_current()
    if not chat_buffer then
      notify.warn("Not in a chat buffer")
      return
    end
    if opts.args == "" then
      chat_buffer:prompt_reservation()
      return
    end
    local ok, err = require("vibing.application.chat.reservations").add(chat_buffer:get_buffer(), opts.args)
    if not ok then
      notify.warn(err)
    end
  end, {
    nargs = "?",
    desc = "Reserve a message to send when this chat's current response finishes",
  })

  vim.api.nvim_create_user_command("VibingReservations", function()
    local chat_buffer = require("vibing.presentation.chat.view").get_current()
    if not chat_buffer then
      notify.warn("Not in a chat buffer")
      return
    end
    local items = require("vibing.application.chat.reservations").list(chat_buffer:get_buffer())
    if #items == 0 then
      notify.info("No reserved messages")
      return
    end
    local lines = { string.format("%d reserved message(s):", #items) }
    for i, item in ipairs(items) do
      table.insert(lines, string.format("%d. %s", i, item))
    end
    notify.info(table.concat(lines, "\n"))
  end, { desc = "List the messages reserved for this chat" })

  vim.api.nvim_create_user_command("VibingCancelReservations", function()
    local chat_buffer = require("vibing.presentation.chat.view").get_current()
    if not chat_buffer then
      notify.warn("Not in a chat buffer")
      return
    end
    local cleared = require("vibing.application.chat.reservations").clear(chat_buffer:get_buffer())
    notify.info(string.format("Cancelled %d reserved message(s)", cleared))
  end, { desc = "Cancel every message reserved for this chat" })

  vim.api.nvim_create_user_command("VibingOrchestrationTree", function(opts)
    require("vibing.presentation.chat.orchestration_controller").handle_tree(opts.args)
  end, {
    nargs = "?",
    complete = "file",
    desc = "Show the orchestration tree this chat belongs to, with each chat's status",
  })

  local function complete_projects(arg_lead)
    return vim.tbl_filter(function(name)
      return vim.startswith(name, arg_lead)
    end, require("vibing.infrastructure.storage.project_store").names())
  end

  for command, definition in pairs({
    VibingProject = {
      handler = "handle_open",
      desc = "Open a project's coordinator chat and overview, creating it if new",
    },
    VibingProjectPause = { handler = "handle_pause", desc = "Stop a project from starting further tasks" },
    VibingProjectResume = { handler = "handle_resume", desc = "Let a paused project start tasks again" },
  }) do
    vim.api.nvim_create_user_command(command, function(opts)
      require("vibing.presentation.project.controller")[definition.handler](opts.args)
    end, { nargs = "?", complete = complete_projects, desc = definition.desc })
  end

  vim.api.nvim_create_user_command("VibingCancelTree", function(opts)
    require("vibing.presentation.chat.orchestration_controller").handle_cancel_tree(opts.args)
  end, {
    nargs = "?",
    complete = "file",
    desc = "Cancel the running turn of this chat and every chat it orchestrates",
  })

  vim.api.nvim_create_user_command("VibingClearAnnotations", function()
    -- Reaches into the RPC handler rather than a presentation controller, unlike the commands
    -- around it. There is no presentation state to own here: annotations live entirely in an
    -- extmark namespace, and this command and the MCP tool both want the same one function. A
    -- controller would be a pass-through with nothing in it. Give annotations real UI state and
    -- this should grow one like the rest.
    local annotations = require("vibing.infrastructure.rpc.handlers.annotations")
    local result = annotations.clear_annotations({})
    local count = #result.cleared_buffers
    if count == 0 then
      notify.info("No annotations to clear")
    else
      notify.info(string.format("Cleared annotations in %d buffer(s)", count))
    end
  end, { desc = "Clear vibing.nvim inline review annotations from all buffers" })

  -- `/compact` は未登録のスラッシュコマンドとして素通しでCLIに届く経路が元からあるが、
  -- それだと `/help` の一覧にも補完にも出ず、知っている人しか使えない。コマンドにすると
  -- 「未送信本文があるなら断る」「claude以外なら断る」を一箇所で言える
  vim.api.nvim_create_user_command("VibingCompact", function(opts)
    require("vibing.application.chat.auto_compact").compact_now(opts.args)
  end, {
    nargs = "?",
    desc = "Send `/compact` to shrink this chat's conversation (optional focus for the summary)",
  })

  vim.api.nvim_create_user_command("VibingSchedule", function(opts)
    local view = require("vibing.presentation.chat.view")
    local chat_buffer = view.get_current()
    if not chat_buffer then
      notify.warn("Not in a chat buffer")
      return
    end

    local bufnr = chat_buffer:get_buffer()
    local chat_file_path = vim.api.nvim_buf_get_name(bufnr)
    if chat_file_path == "" then
      notify.warn("Save this chat before scheduling a request")
      return
    end

    local message = chat_buffer:extract_user_message()
    if not message or vim.trim(message) == "" then
      notify.warn("Write a message under the '## User' header first")
      return
    end

    local AutoResume = require("vibing.application.chat.auto_resume")
    local grace = vim.tbl_get(M.config, "automation", "limits", "grace_sec") or 10

    local fire_at, reason
    if opts.args ~= "" then
      local When = require("vibing.core.utils.when")
      fire_at, reason = When.parse(opts.args)
      if not fire_at then
        notify.warn("Invalid time: " .. tostring(reason))
        return
      end
    else
      -- 別のバックエンドのリセット時刻は、このチャットが待つべき時刻ではない
      local Modes = require("vibing.core.constants.modes")
      local LimitState = require("vibing.infrastructure.storage.limit_state")
      local chat_agent = Modes.resolve_agent(chat_buffer:parse_frontmatter(), M.config)
      local state = LimitState.get_active(vim.fn.fnamemodify(chat_file_path, ":h"), chat_agent)
      if not state then
        notify.warn("No usage limit on record. Give a time, e.g. ':VibingSchedule 30m'")
        return
      end
      fire_at = state.resets_at + grace
    end

    -- 予約本文はバッファにしか無いので、エントリを組む前に保存しておく。保存に失敗したまま
    -- 予約すると、再起動後にfire_scheduled()がディスク上の本文（空）を読み、
    -- "メッセージが空" として黙って予約が失われる。
    vim.api.nvim_buf_call(bufnr, function()
      vim.cmd("silent! write")
    end)
    if vim.bo[bufnr].modified then
      notify.warn("Could not save this chat, so the scheduled message would not survive a restart. Not scheduling.")
      return
    end

    local ok, err = AutoResume.schedule_request(chat_file_path, fire_at, { quiet = true })
    if not ok then
      notify.warn("Could not schedule: " .. tostring(err))
      return
    end

    -- 逃げ道（今すぐ送る手順）まで案内する。<CR>側の予約通知と同じ文面に揃えてあり、
    -- どちらの経路で予約されたかによって案内が変わらないようにしている。
    notify.info(
      string.format(
        "Scheduled for %s (in %s). To send now: :VibingCancelResume, then <CR>.",
        os.date("%Y-%m-%d %H:%M", fire_at),
        AutoResume.format_duration(math.max(fire_at - os.time(), 0))
      )
    )
  end, {
    nargs = "?",
    complete = function()
      return { "15m", "30m", "1h", "2h", "5h" }
    end,
    desc = "Schedule this chat's unsent message to be sent later",
  })

  vim.api.nvim_create_user_command("VibingPendingResumes", function()
    local AutoResume = require("vibing.application.chat.auto_resume")
    local entries = AutoResume.list()
    if #entries == 0 then
      notify.info("No chats are waiting on a usage limit reset or a scheduled send")
      return
    end
    local now = os.time()
    local lines = {}
    for _, entry in ipairs(entries) do
      local when = entry.resets_at
          and string.format(
            "%s (in %s)",
            os.date("%Y-%m-%d %H:%M:%S", entry.resets_at),
            AutoResume.format_duration(math.max(entry.resets_at - now, 0))
          )
        or "reset time unknown"
      local kind = (entry.kind or "auto_resume") == "scheduled" and "scheduled" or "auto-resume"
      table.insert(
        lines,
        string.format(
          "%s - %s [%s, %s, retries used: %d]",
          vim.fn.fnamemodify(entry.chat_file_path, ":t"),
          when,
          kind,
          entry.limit_type or "unknown limit",
          entry.retry_count or 0
        )
      )
    end
    notify.info("Pending resumes:\n" .. table.concat(lines, "\n"))
  end, { desc = "List chats waiting on a usage limit reset or a scheduled send" })

  vim.api.nvim_create_user_command("VibingCancelResume", function(opts)
    local AutoResume = require("vibing.application.chat.auto_resume")

    if opts.args ~= "" and opts.args ~= "all" then
      notify.warn("Usage: :VibingCancelResume [all]")
      return
    end

    if opts.args == "all" then
      notify.info(string.format("Cancelled %d pending resume(s)", AutoResume.cancel(nil)))
      return
    end

    local view = require("vibing.presentation.chat.view")
    local chat_buffer = view.get_current()
    if not chat_buffer then
      notify.warn("Not in a chat buffer. Use ':VibingCancelResume all' to cancel every pending resume.")
      return
    end

    local path = vim.api.nvim_buf_get_name(chat_buffer:get_buffer())
    local Modes = require("vibing.core.constants.modes")
    if AutoResume.cancel(path, Modes.resolve_agent(chat_buffer:parse_frontmatter(), M.config)) > 0 then
      notify.info("Cancelled the pending request for this chat")
    else
      notify.info("This chat has nothing scheduled")
    end
  end, {
    nargs = "?",
    complete = function()
      return { "all" }
    end,
    desc = "Cancel this chat's pending auto-resume or scheduled request (or 'all')",
  })

  vim.api.nvim_create_user_command("VibingReloadCommands", function()
    local commands = require("vibing.application.chat.commands")
    local completion = require("vibing.application.completion")
    local skills = require("vibing.infrastructure.completion.providers.skills")
    local plugin_dirs = require("vibing.infrastructure.plugins.plugin_dirs")

    commands.reload_custom()

    -- Before the provider caches, not after: the skill and agent providers both re-resolve
    -- from this one, so clearing it second would refill them from the list being discarded.
    -- This is also what makes a plugin newly dropped into `.vibing/plugins` take effect.
    plugin_dirs.clear_cache()
    -- Whatever a backend memoised from that list or from the cwd (codex: the plugin argv and the
    -- permission profile) goes with it, so a plugin added or fixed after a warning is read again.
    for _, def in ipairs(require("vibing.core.constants.agents").list()) do
      local descriptor = require(def.descriptor_module)
      if descriptor.clear_caches then
        descriptor.clear_caches()
      end
    end

    completion.clear_cache()
    skills.preload()

    notify.info("Commands and completions reloading...")
  end, { desc = "Reload custom slash commands and completion candidates" })

  vim.api.nvim_create_user_command("VibingCreatePlugin", function(opts)
    local name = vim.trim(opts.args)
    if name == "" then
      vim.ui.input({ prompt = "Plugin name: " }, function(input)
        if input and vim.trim(input) ~= "" then
          M.create_plugin(vim.trim(input))
        end
      end)
      return
    end
    M.create_plugin(name)
  end, {
    nargs = "?",
    desc = "Create a project-local Claude Code plugin under .vibing/plugins/",
  })

  vim.api.nvim_create_user_command("VibingCopyUnsentUserHeader", function()
    local timestamp = require("vibing.core.utils.timestamp")
    local header = timestamp.create_unsent_user_header()

    -- クリップボードプロバイダーを確認
    if vim.fn.has("clipboard") == 1 then
      vim.fn.setreg("+", header)
    else
      -- クリップボードサポートがない場合は無名レジスタに設定
      vim.fn.setreg('"', header)
    end

    notify.info("Copied to clipboard: " .. header)
  end, { desc = "Copy '## User <!-- unsent -->' to clipboard" })

  -- Daily Summary コマンド
  vim.api.nvim_create_user_command("VibingDailySummary", function(opts)
    require("vibing.presentation.daily_summary.controller").handle_daily_summary(opts.args)
  end, {
    nargs = "?",
    desc = "Generate daily summary from project chat files (default: today)",
  })

  vim.api.nvim_create_user_command("VibingDailySummaryAll", function(opts)
    require("vibing.presentation.daily_summary.controller").handle_daily_summary_all(opts.args)
  end, {
    nargs = "?",
    desc = "Generate daily summary from all chat files (default: today)",
  })
end

---現在のアダプターインスタンスを取得
---setup()で初期化されたアダプター（claude_cli, codex_cli, copilot_cli等）を返す
---setup()未実行の場合はnilを返す
---@return Vibing.Adapter? アダプターインスタンス（初期化済みの場合）またはnil
function M.get_adapter()
  return M.adapter
end

--- Resolve the adapter for auxiliary work independently of chat frontmatter.
---@return Vibing.Adapter
function M.get_helper_adapter()
  local config = M.config or Config.get()
  if not M._helper_adapter or M._helper_adapter_config ~= config then
    local selection = require("vibing.core.utils.ai_config").resolve(config, nil, true)
    M._helper_adapter = require("vibing.infrastructure.adapter.factory").create(selection.agent, config)
    M._helper_adapter_config = config
  end
  return M._helper_adapter
end

---現在の設定を取得。setup()未実行の場合はデフォルト設定を返す。
---@return Vibing.Config
function M.get_config()
  return M.config or Config.defaults
end

return M
