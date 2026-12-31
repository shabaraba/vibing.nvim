---@class Vibing.Application.SendMessageUseCase
---メッセージ送信ユースケース
local M = {}

local BufferReload = require("vibing.core.utils.buffer_reload")
local GradientAnimation = require("vibing.ui.gradient_animation")
local ProcessRegistry = require("vibing.infrastructure.adapter.modules.process_registry")
local TurnRegistry = require("vibing.infrastructure.adapter.modules.turn_registry")
local Fs = require("vibing.core.utils.fs")

---@class Vibing.ChatCallbacks
---@field extract_conversation fun(): table 会話履歴を抽出
---@field update_filename_from_message fun(message: string) メッセージからファイル名を更新
---@field start_response fun() レスポンス開始
---@field parse_frontmatter fun(): table Frontmatterを解析
---@field append_chunk fun(chunk: string) チャンクを追加
---@field get_session_id fun(): string|nil セッションIDを取得
---@field update_session_id fun(session_id: string) セッションIDを更新
---@field add_user_section fun() ユーザーセクションを追加
---@field get_bufnr fun(): number バッファ番号を取得
---@field take_question_block fun(): boolean ターン本文の末尾の質問ブロックを選択肢に変える（`question_block.lua`）
---@field render_queued_prompts fun(queued: table[]?): boolean ターン中に積まれた `nvim_ask_question` / `nvim_request_approval` を描く
---@field mark_stop_attempt fun() Stop hook に止められた地点を覚える（`take_question_block` が読む）
---@field insert_choices fun(questions: table) 質問の選択肢を挿入
---@field set_pending_user_text fun(text: string, section: table?) 次のユーザーセクションに差し込む本文と見出しを保存
---@field get_sent_header fun(): Vibing.Utils.Timestamp.Header? このターンが送ったセクションの見出し
---@field mark_parked_on_limit fun()? リミットで弾かれ、自分で再開する予約が張られたことを記録
---@field insert_approval_request fun(tool: string, input: table, options: table) ツール承認要求UIを挿入
---@field show_pending_prompts fun() 走っているターンの途中で溜まっている承認プロンプトを描く
---@field get_session_allow fun(): table セッションレベルの許可リストを取得
---@field get_session_deny fun(): table セッションレベルの拒否リストを取得
---@field clear_turn_id fun() turn_id（と process_id）をクリア
---@field set_turn_id fun(turn_id: string) 待っているターンのIDを設定
---@field get_turn_id fun(): string|nil 待っているターンのIDを取得
---@field get_abandoned_turn_id fun(): string|nil チャット側だけで畳んだ（`abandon_turn`）ターンのID
---@field set_process_id fun(process_id: string)? kill対象のCLIプロセスのIDを設定
---@field clear_sending fun() 送信中フラグを解除
---@field mark_turn_error fun()? このターンがエラーで終わったことを記録（chat_statusのerror判定用）
---@field get_cwd fun(): string|nil worktreeのcwdを取得
---@field on_turn_completed fun()? 正常終了したターンの完了通知（引き継ぎ状態の増分更新用）
---@field adopt_cli_turn boolean? このターンはCLIが自分で始めたものを引き取るだけで、本文はCLIへ送らない

---綴り間違いの警告済み集合。executeは1メッセージごとに走るので、これがないと同じ誤字の
---チャットで送信のたびに同じ警告が出続ける
---@type table<string, boolean>
local warned_modes = {}

---frontmatterの`mode`を検証する（`mode`の意味は core/constants/modes.lua を参照）
---@param mode any frontmatterのmode値
---@return string|nil mode 有効な場合はそのまま、無効な場合はnil
function M._validate_frontmatter_mode(mode)
  if mode == nil then
    return nil
  end

  local Modes = require("vibing.core.constants.modes")
  local valid = Modes.coerce_agent_mode(mode)
  if valid then
    return valid
  end

  -- Key on the type for non-strings: tostring() of a table is its address, which differs on
  -- every re-parse and would defeat the dedupe.
  local shown = type(mode) == "string" and mode or type(mode)
  if not warned_modes[shown] then
    warned_modes[shown] = true
    local valid_list = table.concat(Modes.AGENT_MODES, ", ")
    vim.notify(
      string.format("[vibing] Invalid mode '%s' in frontmatter; expected one of: %s", shown, valid_list),
      vim.log.levels.WARN
    )
  end
  return nil
end

---メッセージを送信
---@param adapter table アダプター
---@param callbacks Vibing.ChatCallbacks チャットバッファへの操作コールバック
---@param message string メッセージ
---@param config table 設定
function M.execute(adapter, callbacks, message, config)
  -- Per-chat adapter override from frontmatter "agent" field
  local original_adapter = adapter
  adapter = M._resolve_adapter(adapter, callbacks, config)

  -- per-chatアダプターが別インスタンスの場合、callbacksに登録してキャンセル経路を確保
  if adapter ~= original_adapter and callbacks.set_adapter then
    callbacks.set_adapter(adapter)
  end

  if not adapter then
    require("vibing.core.utils.notify").error("No adapter configured", "Chat")
    if callbacks.clear_sending then
      callbacks.clear_sending()
    end
    return
  end

  local bufnr = callbacks.get_bufnr()
  local frontmatter = callbacks.parse_frontmatter()

  -- A subagent chat shares its parent's session_id for good, so two buffers can now be pointed at
  -- one session. Two `claude --resume <same id>` processes append to the same transcript file, so
  -- refuse rather than corrupt it. Bail before start_response(), leaving the user's unsent
  -- `## User` message untouched so they can just resend.
  -- Asked of the process registry, not the turn one: a process holds its `--resume` between turns.
  local session_id = callbacks.get_session_id and callbacks.get_session_id() or nil
  local conflict = ProcessRegistry.find_other_holding_session(session_id, bufnr)
  if conflict then
    require("vibing.core.utils.notify").error(
      string.format(
        "Buffer %s is using this same session right now — wait for it to finish.",
        tostring(conflict.chat_bufnr or "?")
      ),
      "Chat"
    )
    if callbacks.clear_sending then
      callbacks.clear_sending()
    end
    return
  end

  M._warn_removed_frontmatter(frontmatter)

  local formatted_prompt = message
  -- system promptにも同じ指示を入れているが、こちらはターンごとのメッセージなので
  -- プロンプトキャッシュの前方一致を壊さない。効かなかったときの保険として重ねておく
  local bound_agent = frontmatter and frontmatter.subagent_id
  if bound_agent then
    formatted_prompt = string.format("[Continuing subagent %s] %s", bound_agent, message)
  end

  local conversation = callbacks.extract_conversation()
  if #conversation == 0 then
    callbacks.update_filename_from_message(message)
  end

  callbacks.start_response()

  -- Start gradient animation
  local buf = callbacks.get_bufnr()
  if buf and vim.api.nvim_buf_is_valid(buf) then
    -- 承認・質問はターンを開いたまま答えを待つので、その間は「こちらの番」の表示に切り替える
    local PendingPrompts = require("vibing.infrastructure.rpc.pending_prompts")
    GradientAnimation.start(buf, {
      is_waiting = function()
        return PendingPrompts.has_for_chat(buf)
      end,
    })
  end

  -- start_response() がバッファに書いた後の状態で読み直す
  frontmatter = callbacks.parse_frontmatter()

  -- Get language code: frontmatter > config
  local language_utils = require("vibing.core.utils.language")
  local lang_code = frontmatter.language
  if not lang_code then
    lang_code = language_utils.get_language_code(vim.tbl_get(config, "chat", "language"), "chat")
  end

  -- Get cwd from frontmatter working_dir
  local session_cwd = callbacks.get_cwd and callbacks.get_cwd() or nil

  -- Get session-level permissions from buffer
  local session_allow = callbacks.get_session_allow()
  local session_deny = callbacks.get_session_deny()

  -- レスポンス中にWrite/Editで変更されたファイルパスを追跡
  local modified_file_paths = {}

  -- このチャットに指示を出したチャット。frontmatter が持つのはパスで、それが唯一
  -- セッションを越えて意味を保つ形なので、モデルに渡すのもパスを一次にする（#641）。
  -- bufnr は「いまの解決結果」として併記されるだけで、相手が開かれていなければ落ちる。
  -- 落ちても行は消えない — パスなら `nvim_chat_send_message` が開き直せる。
  --
  -- **`chat_notifications.enabled` では止めない。** かつてはここで切っていて、理由は
  -- 「通知が無効なら相手を起こす経路が無い」だったが、それが誤り。ワーカーからの
  -- 報告は `nvim_chat_send_message` そのもので、即配達も `queue_if_busy` も設定に依らず動く
  -- ——「報告はワーカーの仕事、通知は watchdog」という規約の、主経路のほうを塞いでいた。
  -- 結果として既定の設定では、ワーカーは報告先を1つも知らないまま走っていた。
  local orchestrators = nil
  local ok_orchestrators, resolved =
    pcall(require("vibing.application.chat.chat_locator").resolve_all, frontmatter.orchestrated_by)
  if ok_orchestrators and #resolved > 0 then
    orchestrators = resolved
  end

  local opts = {
    streaming = true,
    action_type = "chat",
    chat_bufnr = vim.api.nvim_buf_is_valid(bufnr) and bufnr or nil,
    orchestrators = orchestrators,
    mode = M._validate_frontmatter_mode(frontmatter.mode),
    model = frontmatter.model,
    effort = frontmatter.effort,
    process = frontmatter.process,
    -- Read per request, so editing it (or `/profile`) takes effect on the next send.
    profile = frontmatter.profile,
    permissions_allow = frontmatter.permissions_allow,
    permissions_deny = frontmatter.permissions_deny,
    permissions_ask = frontmatter.permissions_ask,
    permissions_session_allow = session_allow,
    permissions_session_deny = session_deny,
    permission_mode = frontmatter.permission_mode,
    env = frontmatter.env,
    language = lang_code,
    cwd = session_cwd,
    _worktree_root = require("vibing.core.utils.git_snapshot").worktree_root(session_cwd),
    on_tool_use = function(tool, file_path, _command)
      if (tool == "Write" or tool == "Edit" or tool == "MultiEdit" or tool == "NotebookEdit") and file_path then
        modified_file_paths[file_path] = true
      end
    end,
    on_stop_blocked = function()
      if callbacks.mark_stop_attempt then
        callbacks.mark_stop_attempt()
      end
    end,
    -- 常駐プロセス（duplex）が回収され、まだ報告していない background subagent を連れていった
    -- ときの起床（#840）。`adapter/` から `application/` を require しないための経路 —
    -- 「このチャットにターンが必要か」はアダプタの問いではない（`outstanding_subagents.lua`）。
    -- ここだけ `on_approval_required` などと違ってターンをまたいで生き残る: プロセスはターンより
    -- 長生きするので、これを呼ぶのは「これを渡したターン」ではなく、そのプロセスの最後のターン
    on_subagents_orphaned = function(unreported, recovered, process_killed)
      require("vibing.application.chat.outstanding_subagents").wake_orphaned(
        bufnr,
        unreported,
        recovered,
        process_killed
      )
    end,
    -- 常駐プロセスのCLIがターンの合間に自分で始めたターン（background subagentの完了報告）を
    -- このチャットに引き取らせる。`on_subagents_orphaned` と同じくプロセスの寿命に属する
    on_cli_turn = function(notice, handle)
      require("vibing.application.chat.cli_initiated_turn").adopt(bufnr, notice, handle)
    end,
    _adopt_cli_turn = callbacks.adopt_cli_turn == true or nil,
    on_approval_required = function(tool, input, options, hook_request_id, waiting, kind)
      -- permission.lua の vim.schedule 内から呼ばれるためすでにメインスレッド上
      -- 二重 vim.schedule を避けることで _pending_approval が add_user_section より確実に先に設定される
      --
      -- `kind` は「どのチャネルの承認か」（#861）。落とすと、プロンプトは描かれ、ユーザーは
      -- 答えられ、**その答えだけが別レイヤの語彙検証に落ちて捨てられる** — どこにもエラーが
      -- 出ないまま、CLI は待ち上限まで放置される
      callbacks.insert_approval_request(tool, input, options, hook_request_id, waiting, kind)

      -- `waiting` は「このプロンプトは走り続けているターンを止めている」（#778）。
      -- kill する経路ではプロセスが死に、`_handle_response` → `add_user_section` が描画の
      -- 合流点になるが、待たせる経路ではターンが終わらないのでその合流点が来ない。
      -- ここで描かないとプロンプトは保存されるだけで画面に出ず、フックは上限まで待つ。
      -- 逆に kill 経路でも描くと、`_handle_response` の描画と二重になる
      if waiting then
        callbacks.show_pending_prompts()
      end
    end,
  }

  if adapter:supports("session") then
    adapter:cleanup_stale_sessions()
    opts._session_id = callbacks.get_session_id()
    opts._session_id_explicit = true

    -- forkは新しいsession_idへ分岐させるが、subagentチャットは分岐させてはいけない。
    -- subagentのtranscriptは親のsession_idのディレクトリにあり、--fork-sessionを付けると
    -- SendMessageが "No transcript found for agent ID" で失敗する（実CLIで確認済み）
    if frontmatter.subagent_id then
      opts._subagent_id = frontmatter.subagent_id
    elseif frontmatter.forked_from then
      opts._is_fork = true
    end
  end

  if adapter:supports("streaming") then
    -- チャンクはここで `vim.schedule` しない。渡してくる `event_renderer` の `emit` が既に
    -- `vim.schedule` の中から呼んでいる。もう1段重ねると、1段で届くターンの終わり（下の
    -- `_handle_response`）と Stop hook の記録（`on_stop_blocked`）に追い越され、返答の末尾が
    -- `### Tokens` と次の `## User` の下に書かれ、質問ブロックも書き終わる前に探される
    local turn_id, process_id = adapter:stream(formatted_prompt, opts, function(chunk, chunk_turn_id)
      callbacks.append_chunk(chunk, chunk_turn_id)
    end, function(response)
      vim.schedule(function()
        M._handle_response(response, callbacks, adapter, config, modified_file_paths, message)
      end)
    end)
    -- 2つ別々に記録する。turn_id は「どのターンの結果を待っているか」（chunk と response の
    -- staleness 判定）、process_id は「何を kill するか」。同じ値だった頃は片方で足りていたが、
    -- 常駐プロセス（#774）では後者だけがプロセスを指し続ける
    if turn_id and callbacks.set_turn_id then
      callbacks.set_turn_id(turn_id)
    end
    if process_id and callbacks.set_process_id then
      callbacks.set_process_id(process_id)
    end
  else
    local response = adapter:execute(formatted_prompt, opts)
    M._handle_response(response, callbacks, adapter, config, modified_file_paths, message)
  end
end

---セッションエラーかどうかを判定
---
---プロバイダが返すリクエスト拒否（`invalid_request_error`）は、この1回の送信が拒否された
---だけでセッションは生きている。本文中の `invalid` の一語でセッションエラーと見なすと、
---会話がそのまま再開できるのにIDを捨ててしまう。
---@param error_msg string エラーメッセージ
---@return boolean
local function is_session_error(error_msg)
  local lower_msg = error_msg:lower()
  if lower_msg:find("invalid_request_error", 1, true) then
    return false
  end
  return lower_msg:match("session") or lower_msg:match("invalid") or lower_msg:match("expired")
end

---レスポンスを処理
---@param response table アダプターからのレスポンス
---@param callbacks Vibing.ChatCallbacks
---@param adapter table アダプター
---@param config table 設定
---@param modified_file_paths table<string, boolean> ツールイベントで検知した変更ファイル
---@param message string|nil 送信したユーザーメッセージ（リミットで弾かれた場合の再予約に使う）
function M._handle_response(response, callbacks, adapter, config, modified_file_paths, message)
  -- キャンセル済みの古いリクエストが遅れて完了した場合、現在アクティブなターンIDと
  -- 一致しないレスポンスは無視する（新しいリクエストの結果を上書きさせない）。
  --
  -- `current_turn_id`がnilなのは「まだ何も送っていない」だけでなく、「常駐プロセス側は
  -- 先に手放されたが、このレスポンスは`vim.schedule`越しにまだ届いていない」でもありうる
  -- （`ChatBuffer:abandon_turn`）。後者を「まだ送っていない」と区別せず通すと、
  -- 一度畳んだターンをここでもう一度完了させてしまうので、`current_turn_id`が空でも
  -- 畳んだターンIDと一致するレスポンスは同じく古いものとして捨てる
  local incoming_turn_id = response._turn_id
  local RequestDiff = require("vibing.core.utils.request_diff")
  if incoming_turn_id and callbacks.get_turn_id then
    local current_turn_id = callbacks.get_turn_id()
    local abandoned_turn_id = callbacks.get_abandoned_turn_id and callbacks.get_abandoned_turn_id()
    local is_stale = (current_turn_id and incoming_turn_id ~= current_turn_id)
      or (not current_turn_id and incoming_turn_id == abandoned_turn_id)
    if is_stale then
      -- このリクエストは破棄されるので、両経路のベースラインも破棄する
      -- （どちらが使われるかはここまで来ないと決まらない）
      RequestDiff.clear(incoming_turn_id)
      require("vibing.core.utils.git_snapshot").clear(incoming_turn_id)
      require("vibing.application.chat.worktree_binding").clear(incoming_turn_id)
      return
    end
  end

  if callbacks.clear_sending then
    callbacks.clear_sending()
  end

  -- 「このターンがセッション最初のターンか」は、下の `update_session_id` が走る前にしか
  -- 分からない。トークン章の `floor` 行はこれを見て出す（会話ゼロ時のプロンプトサイズ＝床）
  local started_fresh_session = callbacks.get_session_id and callbacks.get_session_id() == nil

  -- Stop gradient animation
  local bufnr = callbacks.get_bufnr()
  if bufnr and vim.api.nvim_buf_is_valid(bufnr) then
    GradientAnimation.stop(bufnr)
  end

  -- Lua側タイムアウトによるセッション破損検出
  if response._session_corrupted then
    -- このターンの差分は出さずに抜けるので、両経路のベースラインもここで捨てる
    -- （どちらも「レスポンス処理の最後に必ずclearする」契約になっている）
    local corrupted_turn_id = incoming_turn_id or (callbacks.get_turn_id and callbacks.get_turn_id())
    RequestDiff.clear(corrupted_turn_id)
    require("vibing.core.utils.git_snapshot").clear(corrupted_turn_id)
    require("vibing.application.chat.worktree_binding").clear(corrupted_turn_id)
    if callbacks.mark_turn_error then
      callbacks.mark_turn_error()
    end
    callbacks.update_session_id(nil)
    callbacks.append_chunk("\n\n**Session Timeout:** The previous session could not be resumed.")
    callbacks.append_chunk("\n*Session has been reset. Your next message will start a new session.*")
    callbacks.add_user_section()
    -- NOTE: clear_turn_id() は呼ばない（次のsend_message()でkillする）
    return
  end

  -- 使用量リミットで弾かれた場合の扱い:
  --   1. プロジェクト単位のリセット時刻を記録し、次の送信を事前に予約へ回せるようにする
  --   2. 弾かれたターンの本文（何も出力せず弾かれた場合）か継続文言（途中まで進んでいた場合）を
  --      未送信Userセクションとして書き戻し、リセット後に送る予約を張る
  --   3. 予約に回せなかった場合だけ、従来の auto_resume（固定プロンプト）にフォールバックする
  -- リミット以外で正常終了したときはリトライ budget とリセット時刻の記録をクリアする。
  local AutoResume = require("vibing.application.chat.auto_resume")
  local LimitState = require("vibing.infrastructure.storage.limit_state")
  local chat_file_path = (bufnr and vim.api.nvim_buf_is_valid(bufnr)) and vim.api.nvim_buf_get_name(bufnr) or nil
  local chat_dir = chat_file_path and vim.fn.fnamemodify(chat_file_path, ":h") or nil
  -- 記録も解除もバックエンド単位。誰がリミットに当たったか（誰のリクエストが通ったか）は
  -- 実際に走ったアダプターそのものが答えで、ターン中に書き換わりうるfrontmatterではない。
  local agent = require("vibing.infrastructure.adapter.factory").agent_id(adapter)

  if response._rate_limit_info then
    pcall(LimitState.record, response._rate_limit_info, chat_dir, agent)
    local rescheduled = false
    local ok, result = pcall(
      M._reschedule_rejected_message,
      callbacks,
      chat_file_path,
      response._rate_limit_info,
      message,
      config,
      M._turn_progressed(response, modified_file_paths)
    )
    if ok then
      rescheduled = result
    end
    local parked = rescheduled
    if not rescheduled then
      local resumed_ok, armed = pcall(AutoResume.on_rate_limited, chat_file_path, response._rate_limit_info)
      parked = resumed_ok and armed == true
    end
    -- 自分で再開するターンは、購読者から見れば中間停止（`completion_notifier` の分岐2）
    if parked and callbacks.mark_parked_on_limit then
      callbacks.mark_parked_on_limit()
    end
  elseif not response.error then
    pcall(AutoResume.on_success, chat_file_path)
    pcall(LimitState.clear, chat_dir, agent)
    -- ターンが選択肢付きの質問で終わっていれば、ここで選択肢に変える。**`### Tokens` と
    -- `### Modified Files` より前**でなければならない: どちらもアシスタント本文の末尾に追記され、
    -- 質問ブロックは「ターンが最後に書いたもの」としてしか認めない（`question_block.lua`）
    if callbacks.take_question_block then
      pcall(callbacks.take_question_block)
    end
    -- ツール形の質問・確認要求は、本文の末尾を見るブロック経路とは別に、ターンの終わりに
    -- キューを流して描く。ここも `### Tokens` / `### Modified Files` より前。ブロックが
    -- 残っていても `insert_choices` を上書きするので、両方あるときはツール呼び出しが勝つ
    if callbacks.render_queued_prompts then
      pcall(callbacks.render_queued_prompts, response._queued_prompts)
    end
  else
    -- リミット以外のエラーで終わったターンも、未送信Userセクションは消費済み。予約
    -- （scheduled）を残すと、その後そこに入った別のテキスト（書きかけの続きや承認UIの
    -- 選択肢）をタイマーが送ってしまうので破棄する。auto_resume側のリトライbudgetは
    -- リミットを観測したときにしか動かさないので、ここでは触らない。
    pcall(AutoResume.discard_scheduled, chat_file_path)
  end

  if response.error and not response._cancelled then
    -- 停止理由を error と書くのは、この2つを除いた場合だけ。どちらも「待っている」のであって
    -- 「壊れた」ではなく、`chat_status` がそう報告すると `completion_notifier` の分岐2が
    -- 例外扱いして親を起こし、オーケストレーターは動いているワーカーを失敗と読む:
    --
    --   * `_cancelled` — `ask` の承認要求はターンをkillして戻る（待てないバックエンド）。
    --     理由はその時点で `insert_approval_request` が書いている
    --   * `_rate_limit_info` — リミットで弾かれたターン。上の分岐が予約や auto_resume に
    --     回しているので、これは自動で再開する「待ち」。`response.error` はリミットの本文が
    --     入ったまま残る（`RateLimit.merge` はそれを入力に使うだけでクリアしない）ので、
    --     ここで除外しないと必ず error になる
    if callbacks.mark_turn_error and not response._rate_limit_info then
      callbacks.mark_turn_error()
    end
    callbacks.append_chunk("\n\n**Error:** " .. response.error)

    if not response._stalled and is_session_error(tostring(response.error)) and callbacks.get_session_id() then
      callbacks.update_session_id(nil)
      callbacks.append_chunk("\n\n*Session has been reset. Your next message will start a new session.*")
      vim.notify("[vibing] Session error detected - session has been automatically reset", vim.log.levels.WARN)
    end
  end

  -- セッションIDはプロセスが握っているものなので、プロセスで引く。ターンIDで引いていた頃は
  -- 両者が同値だったから通っていただけで、常駐プロセス（#774）の2ターン目では nil になる
  local new_session_id = nil
  if adapter:supports("session") and response._process_id then
    new_session_id = adapter:get_session_id(response._process_id)
    if new_session_id and new_session_id ~= callbacks.get_session_id() then
      callbacks.update_session_id(new_session_id)
    end
  end

  if callbacks.clear_forked_from then
    callbacks.clear_forked_from()
  end

  -- 差分セクションより前に出す。finalize系が `### Modified Files` を書いてから
  -- `add_user_section()` まで進むので、ここを逃すと差分の下に潜り込む。
  --
  -- 上の `_session_corrupted` 分岐がここより先に return するが、そちらに章が要らないのは
  -- 意図的で、かつ何も失われない。あのタイムアウトは「最初のsystemイベント」で解除される
  -- （cli_event_processor の handle_system_event）ので、発火したということはCLIがinitすら
  -- 出していないということ。assistantメッセージが1本も無いので `requests` は0で、
  -- `TokenUsage.format` はどのみち nil を返す
  pcall(M._report_token_usage, response, callbacks, config, started_fresh_session)

  local GitSnapshot = require("vibing.core.utils.git_snapshot")

  local turn_id_for_diff = incoming_turn_id or (callbacks.get_turn_id and callbacks.get_turn_id())

  -- 経路の選択:
  --   1. PreToolUseでツリースナップショットのベースラインが取れていて、
  --   2. そのworktreeで他のターンと重なっていない
  -- なら git snapshot（Bash由来の変更も拾える）。どちらか欠ければ request_diff に落ちる。
  --
  -- 2つ目の条件が要るのは、ツリーが共有状態だからで、同じworktreeで並行して走っている
  -- 別チャットのBash変更をこのターンの成果として書いてしまうため。取りこぼす方がまだ正確。
  --
  -- 重なりの判定は2つ必要で、片方だけでは足りない:
  --   - `had_overlap` は、ベースラインを取った時点で開いていた他リクエストのウィンドウを
  --     記録したもの。ここでレジストリを見るだけだと、先に終わった側しか相手を見つけられず、
  --     後に終わった側（相手の変更を実際に取り込んでしまう側）が素通りする
  --   - レジストリ照会は、ベースラインを取れなかった（スナップショット失敗など）ために
  --     git_snapshot からは見えないストリームを拾う保険
  local snapshot_root = GitSnapshot.get_root(turn_id_for_diff)
  local overlapping = snapshot_root
    and (
      GitSnapshot.had_overlap(turn_id_for_diff)
      or TurnRegistry.find_other_writing_in(snapshot_root, turn_id_for_diff) ~= nil
    )
  local use_snapshot = snapshot_root ~= nil and not overlapping

  -- ツールイベントが1つも無くてもスナップショットは差分を持ちうる（Bashで書き換えた場合）。
  -- ベースラインは「変更しうるツール」が動いたときにしか取られないので、読み取りだけの
  -- ターンではここも空振りしない。
  local has_file_changes = next(modified_file_paths or {}) ~= nil

  -- フォールバックのバックアップは、スナップショット経路が **実際に差分を出せてから** 捨てる。
  -- 先に捨ててしまうと、2回目のスナップショットやdiff呼び出しが失敗した（権限・ディスク・
  -- 途中でworktreeが消えた等）ときに退避先が無く、そのターンの変更が何の通知もなく消える。
  -- それはこの置き換えが無くそうとしている失敗そのものなので、順序を逆にはできない。
  local handled = false
  if use_snapshot then
    handled = M._finalize_snapshot_diff(callbacks, turn_id_for_diff, modified_file_paths)
    if handled then
      RequestDiff.clear(turn_id_for_diff)
    end
  end

  if not handled then
    -- ここのclearは、スナップショット経路を通らなかった場合（git管理外・重なり検出）のための
    -- もの。上のfinalizeがfalseを返して落ちてきた場合は既にclear済みだが、clearは冪等
    GitSnapshot.clear(turn_id_for_diff)

    if has_file_changes then
      -- フォールバック: PreToolUseフックで退避した変更前内容からpatchを生成。
      -- 外部プロセスを使わず、触ったファイル数分のvim.diff()だけで完結する。
      M._finalize_request_diff(callbacks, turn_id_for_diff, modified_file_paths)
    else
      -- スナップショットを試したのに取れず、しかもツールイベントも1つも無かった場合は、
      -- 退避先が両方とも空になる。Bashだけで完結したターンではこれが起こりうる。そのときは
      -- 「変更なし」と見分けがつかない — Bash由来の変更が黙って消えるという、この仕組みが
      -- 無くそうとしている失敗そのものになる。頻度は低いが、黙るわけにはいかないので通知する。
      if use_snapshot then
        vim.notify(
          "[vibing] Could not read this turn's changes: the working tree snapshot failed, "
            .. "and no tool reported a file. Check `git status` — any changes are still on disk.",
          vim.log.levels.WARN
        )
      end
      RequestDiff.clear(turn_id_for_diff)
      callbacks.add_user_section()
    end
  end

  -- worktreeへ入ったターンなら `working_dir` を書く。**差分を出し終えたあと** でなければ
  -- ならない: フォールバック経路の `base_dir` はfrontmatterを今読むので、先に書き換えると
  -- このターンの退避（旧cwd基準）と基準ディレクトリ（新cwd）が食い違う
  pcall(function()
    require("vibing.application.chat.worktree_binding").resolve(turn_id_for_diff, bufnr)
  end)

  -- バックグラウンド subagent を残して閉じたターンの起床（#820）。**差分の確定より後**に置くのは、
  -- これが `## Notice` として新しいターンを始める送信であり、このターンの成果を書き終える前に
  -- 次を始めると両者が同じバッファ末尾を取り合うため。
  --
  -- **`vim.schedule` に包むのも同じ理由から。** スナップショット/リクエスト差分経路の
  -- `add_user_section`（＝`_finish_turn`。`self._assistant_header_line` の終了時刻スタンプと、
  -- このターン自身の未送信 `## User` セクションを書く）は `vim.schedule` 越しに走る
  -- （`_emit_diff_output`）。ここを同期のまま呼ぶと、起床が同じtick内に新しいターンを送信し、
  -- `send_message()` → `start_response()` が `_assistant_header_line` を新しいターンの行番号で
  -- 上書きしてしまう — その後で走る現ターンの `_finish_turn` は自分の終了時刻を新しいターンの
  -- ヘッダーに書き込み、しかも `_assistant_header_line` を nil に戻すので、新しいターン自身の
  -- 完了時にはもう何も書けない。`vim.schedule` で後ろに並べれば、既にスケジュール済みの
  -- `_finish_turn` が先に走ってから起床するので、この取り合いにならない
  -- （変更なしの分岐は既に同期で閉じているので、ここを遅らせても害はない）
  vim.schedule(function()
    pcall(require("vibing.application.chat.outstanding_subagents").wake, response, bufnr)
  end)

  -- 引き継ぎ状態の増分更新は、正常に終わったターンについてだけ走らせる。エラー・キャンセル・
  -- リミットで止まったターンは「完了した交換」ではないので、状態に最新のものとして混ぜない。
  -- `vim.schedule` 越しにするのは、`_emit_diff_output` が既に積んだ `_finish_turn` より後で
  -- 走らせるため: assistant 本文（と差分の脚注）が書き終わってからでないと、引き継ぐ交換が
  -- 途中までしか読めない。古い（stale な）応答は上の冒頭で return 済みなのでここには来ない。
  if not response.error and not response._cancelled and not response._rate_limit_info and callbacks.on_turn_completed then
    vim.schedule(function()
      local ok_callback, callback_err = pcall(callbacks.on_turn_completed)
      if not ok_callback then
        vim.notify(
          "[vibing] Turn-completion callback failed: " .. tostring(callback_err),
          vim.log.levels.WARN
        )
      end
    end)
  end

  -- NOTE: clear_turn_id() は呼ばない
  -- 次のsend_message()時にkillすることで、ゾンビプロセス対策になる
end

---バッファ末尾から直近のCodex累計マーカーを読む
---
---通常は直前の返答にあるので小さいtailだけで見つかる。返答が長い場合だけ倍々に広げ、巨大な
---チャット全文を毎ターンLuaテーブルへコピーしない。`chat.lua`のcontext_size走査と同じ形。
---@param bufnr number|nil
---@return Vibing.CumulativeTokenTotals|nil
local function read_last_cumulative_totals(bufnr)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end

  local TokenUsage = require("vibing.core.utils.token_usage")
  local total_lines = vim.api.nvim_buf_line_count(bufnr)
  local chunk_size = 500
  while true do
    local from = math.max(0, total_lines - chunk_size)
    local totals = TokenUsage.find_last_cumulative_totals(vim.api.nvim_buf_get_lines(bufnr, from, total_lines, false))
    if totals or from == 0 then
      return totals
    end
    chunk_size = chunk_size * 2
  end
end

---このターンのトークン内訳をチャットに出し、コンテキストが育っていれば直下に警告を添える
---
---出すのは「返答の長さ」ではなく「リクエスト数 × コンテキストサイズ」。ツール1回ごとに
---APIリクエストが1本増え、そのたびに会話全体を読み直すので、200kのチャットでツールを10回
---呼べばそのターンだけで2Mトークン読んでいる。自動コンパクトはコンテキスト上限の手前
---（実測で約93万）でしか動かないため、ここまで育つ過程は誰も止めない。
---
---使用量を報告しないバックエンドでは `_token_usage` が無く、`format` が nil を返して何も
---出ない。セッション累計しか返さないバックエンド（`TokenUsage.cumulative`）では、直前に書いた
---見出しの正確な累計との差を取り、通常はターン単位に戻してから表示する。呼び出し側はpcallしているので、ここでの失敗が
---ターンを壊すことはない。
---@param response table
---@param callbacks table
---@param config Vibing.Config|nil
---@param started_fresh_session boolean|nil ターン開始時点で session_id が無かったか
function M._report_token_usage(response, callbacks, config, started_fresh_session)
  local settings = vim.tbl_get(config or {}, "chat", "context")
  local show_usage = vim.tbl_get(config or {}, "ui", "usage", "enabled") ~= false

  local TokenUsage = require("vibing.core.utils.token_usage")
  -- Luaでは 0 が truthy なので、`warn_context = 0` はここで既定値に差し替えられずそのまま
  -- 通る。それが意図で、`TokenUsage.warning` 側の `warn_context <= 0` が「警告だけ止めて
  -- 内訳は出す」という指定として受ける。`or` が拾うのは未設定と数値でない値だけ
  local warn_context = (settings and tonumber(settings.warn_tokens)) or TokenUsage.DEFAULT_WARN_CONTEXT

  local acc = response._token_usage
  if TokenUsage.is_cumulative(acc) then
    local bufnr = callbacks.get_bufnr and callbacks.get_bufnr()
    local previous = read_last_cumulative_totals(bufnr)
    acc = TokenUsage.cumulative_delta(acc, previous, started_fresh_session)

    local section = TokenUsage.section(acc)
    if section and show_usage then
      callbacks.append_chunk("\n\n" .. section)
    end
    return
  end

  if not TokenUsage.format(acc) then
    -- 報告できるものが無いターン。前ターン記録も更新しない — 更新すると、次のターンが
    -- 「何も起きなかった時刻」との差でTTLを判定してしまう
    return
  end

  -- 診断が落ちても章そのものは出す。トークン内訳は #669 のまま有用で、原因の1行のために
  -- 全部を落とすのは割に合わない
  local diagnosed, extras = pcall(M._turn_diagnosis, acc, response, callbacks, started_fresh_session)
  if not diagnosed then
    extras = {}
  end

  -- 警告は章の中に含まれる。通知ではなくバッファに残すのは、`vim.notify` は次のターンを
  -- 読む頃には消えていて、読み手がコストを実際に見ている唯一の瞬間（この章）に何も
  -- 無いことになるため
  local section = show_usage and TokenUsage.section(acc, warn_context, extras)
    or TokenUsage.warning(acc.context, warn_context)
  if not show_usage and section then
    section = "### Tokens <!-- context=" .. tostring(acc.context or 0) .. " -->\n" .. section
  end
  if section then
    callbacks.append_chunk("\n\n" .. section)
  end
end

---このターンに添える `floor` 行と rewrite 注記を作り、次ターン用に今回の状態を記録する
---
---原因判定に要る「前ターンのmodel・version・compactedか」はCLIプロセスと共に消えるので、
---`.vibing/turn-state.json` に持ち越す。frontmatter ではなくそちらなのは、これが会話ではなく
---計測用メタデータで、ユーザーが読む・編集する意味が無いため。
---
---失敗しても章そのものは出す: 診断が欠けたトークン内訳は #669 の表示のままで、有用性が
---落ちるだけで壊れてはいない。
---@param acc table
---@param response table
---@param callbacks table
---@param started_fresh_session boolean|nil
---@return table extras `TokenUsage.section` の第3引数
function M._turn_diagnosis(acc, response, callbacks, started_fresh_session)
  local TokenUsage = require("vibing.core.utils.token_usage")
  local PrefixRewrite = require("vibing.core.utils.prefix_rewrite")
  local TurnState = require("vibing.infrastructure.storage.turn_state")

  local cli_info = type(response._cli_info) == "table" and response._cli_info or {}
  local extras = {}

  if started_fresh_session then
    -- `first_context` であって `context` ではない。`context` はターン中に見た最大値なので、
    -- 初回ターンでもツール呼び出しが1回でも挟まれば2回目以降のリクエストにツール結果が積まれ、
    -- そのターン自身が生んだ会話内容が床に混ざる。床は「システムプロンプト＋ツールスキーマ＋
    -- メモリファイルだけ」で、それが載っているのは何も喋る前の最初のリクエストだけ
    extras.floor = TokenUsage.floor(acc.first_context, cli_info)
  end

  local bufnr = callbacks.get_bufnr and callbacks.get_bufnr()
  local chat_path = bufnr and vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_get_name(bufnr) or nil
  if not chat_path or chat_path == "" then
    return extras
  end

  local frontmatter = callbacks.parse_frontmatter and callbacks.parse_frontmatter() or {}
  local current = {
    at = os.time(),
    -- ターンの開始時刻。`at`（終了時刻）とは別に持つのは、TTL の経過時間が「前ターンの終わり
    -- →このターンの最初のリクエスト」で、`at` 同士で引くとこのターン自身の所要時間が
    -- 上乗せされ、長いターンほど TTL 切れを誤って主張する方向に偏るため
    started_at = type(cli_info.started_at) == "number" and cli_info.started_at or nil,
    -- model はCLIが `init` で報告した値だけを採る。frontmatter に落とさないのは、片方が
    -- `claude-opus-5` でもう片方が `opus` という別の語彙で、init を1ターン取りこぼしただけで
    -- 「モデルが変わった」と嘘をつくため。init が無ければ nil のまま、この原因は主張しない
    model = cli_info.model,
    effort = frontmatter.effort,
    version = cli_info.version,
    compacted = cli_info.compacted == true,
    -- 前ターンと比べるために記録する。MCP サーバーの切断・再接続でツール数が動くと
    -- プレフィックスが変わる（#808）。init を取りこぼしたターンは nil のまま主張しない
    tools = type(cli_info.tools) == "number" and cli_info.tools or nil,
    mcp_servers = type(cli_info.mcp_servers) == "number" and cli_info.mcp_servers or nil,
  }

  -- 新しいセッションの初回ターンは、そのチャットに履歴があっても（`/new-session` 直後など）
  -- プレフィックスを丸ごと書く。それはキャッシュを埋めているのであって取り逃しではないので、
  -- `PrefixRewrite.detect` が前ターン無しを弾くのと同じ理由でここでも黙る。前ターン記録は
  -- 更新する — 次のターンはこのターンと比べるのが正しい
  if not started_fresh_session then
    -- `get_cwd()` が答えるのは frontmatter に `working_dir` があるチャット（worktree 運用）
    -- だけで、通常の `:VibingChat` では nil。そのまま渡すとプロジェクト層
    -- （`CLAUDE.md` / `.claude/rules/*.md` / `.vibing/system-prompt.md`）の走査が丸ごと飛び、
    -- 一番気付きにくい原因が一番普通の運用で黙る。CLI が実際に走るディレクトリ＝プロンプト
    -- ソースが実際に読まれる場所まで落とす（差分の基準ディレクトリと同じ解決順）
    local Git = require("vibing.core.utils.git")
    local cwd = (callbacks.get_cwd and callbacks.get_cwd()) or Git.get_root(nil) or vim.fn.getcwd()
    extras.rewrite = PrefixRewrite.note(PrefixRewrite.detect(acc, TurnState.load(chat_path), current, cwd))
  end

  TurnState.record(chat_path, current)
  return extras
end

---弾かれたターンが途中まで進んでいたか
---
---進んでいたなら、そのユーザーメッセージも部分的な作業もセッションのtranscriptに残っている。
---同じ本文を送り直すとモデルは同じ依頼を2回受け取り、済んだ作業をやり直しかねないので、
---呼び出し側はここがtrueのときだけ継続文言に切り替える。
---
---判定は「モデルが何か出力したか」だけを見る。content にはテキストdeltaとツール結果の表示が
---入る（cli_event_processor）ので、非空ならAPI呼び出しは通っている。空ならリミットは
---ターンの入口で弾いたということなので、本文を送り直す従来の挙動が正しい。
---@param response table
---@param modified_file_paths table<string, boolean>|nil
---@return boolean
function M._turn_progressed(response, modified_file_paths)
  if next(modified_file_paths or {}) ~= nil then
    return true
  end
  local content = response and response.content
  return type(content) == "string" and vim.trim(content) ~= ""
end

---リミットで弾かれたメッセージを、リセット後に再送する予約に切り替える
---
---本文はバッファの未送信Userセクションが唯一の置き場所なので、ここではJSONに複製せず
---set_pending_user_textで次のセクションに差し込むよう予約するだけにする。
---セクション生成は_handle_response内の3経路から行われ、いずれもvim.schedule越しなので、
---直接書き込むとどれが走るかで競合する。
---@param callbacks Vibing.ChatCallbacks
---@param chat_file_path string|nil
---@param info Vibing.RateLimitInfo
---@param message string|nil 弾かれたユーザーメッセージ
---@param config table
---@param progressed boolean|nil 弾かれたターンが途中まで進んでいたか（M._turn_progressed）
---@return boolean rescheduled 予約に切り替えられたか
function M._reschedule_rejected_message(callbacks, chat_file_path, info, message, config, progressed)
  local opts = (config and vim.tbl_get(config, "automation", "limits", "queue")) or {}
  if not opts.enabled then
    return false
  end
  if not chat_file_path or chat_file_path == "" or not message or vim.trim(message) == "" then
    return false
  end
  if not callbacks.set_pending_user_text then
    return false
  end

  -- リセット時刻が分からない場合は予約時刻を決められない。固定プロンプトを投げ直す
  -- auto_resume のフォールバック待ちにする方が、当てずっぽうの時刻で再送するより無害。
  if not info.resets_at then
    return false
  end

  local PendingResume = require("vibing.infrastructure.storage.pending_resume")
  local existing = PendingResume.get(chat_file_path)

  -- `message` is whatever the turn sent, and an auto_resume continuation is a turn too: fire()
  -- sends `opts.prompt` ("Continue from where you left off.") through the ordinary send path.
  -- Converting that to a scheduled request would write a sentence the user never typed into the
  -- buffer as their own message, and swap auto_resume's max_retries budget (default 1) for
  -- scheduled_requests' (default 3). fire() marks the entry in_flight before sending, so an
  -- in-flight auto_resume entry is exactly that case; hand it back to on_rate_limited, which
  -- owns that budget. A scheduled entry in flight is the documented re-schedule loop and stays.
  if existing and (existing.kind or "auto_resume") == "auto_resume" and existing.state == "in_flight" then
    return false
  end

  local retry_count = (existing and existing.retry_count or 0) + 1

  local AutoResume = require("vibing.application.chat.auto_resume")
  local grace = (config and vim.tbl_get(config, "automation", "limits", "grace_sec")) or 10

  local ok, reason = AutoResume.schedule_request(chat_file_path, info.resets_at + grace, {
    limit_type = info.limit_type,
    retry_count = retry_count,
    max_retries = opts.max_retries or 3,
  })
  if not ok then
    vim.notify(
      string.format("[vibing] Not re-scheduling %s: %s", vim.fn.fnamemodify(chat_file_path, ":t"), tostring(reason)),
      vim.log.levels.WARN
    )
    return false
  end

  local sent = callbacks.get_sent_header()
  if progressed then
    local text, section = require("vibing.application.chat.delivery_message").resumption(
      M._continuation_prompt(config),
      sent,
      callbacks.get_bufnr()
    )
    callbacks.set_pending_user_text(text, section)
  else
    -- 送り直すのは同じ本文なので、見出し（配達の種別と送信元、質問への回答欄の印）もそのまま
    -- 引き継ぐ。素の `## User` に書き戻すと、誰から届いた依頼だったかがバッファから消える
    local keeps_header = sent and (sent.kind ~= "User" or sent.question_answer)
    callbacks.set_pending_user_text(message, keeps_header and sent or nil)
  end
  return true
end

---途中まで進んだターンを再開させる一言
---
---auto_resume_on_limit.prompt を流用する。意味が「リミット後にセッションを続けるための一言」で
---同じであり、既定値の置き場所を1つに保つため。auto_resume が無効でも値そのものは読める。
---@param config table
---@return string
function M._continuation_prompt(config)
  local prompt = config and config.automation and vim.tbl_get(config, "automation", "limits", "continue_prompt")
  if type(prompt) == "string" and vim.trim(prompt) ~= "" then
    return prompt
  end
  return "Continue from where you left off."
end

---変更ファイルを1行にまとめる
---
---全ファイルを並べていた頃の名残でこの節が縦に伸び、`patch_viewer` のファイル一覧と完全に
---重複していた。差分を見る導線は `gd`（フロート）1本なので、チャットに残すのは「何件、
---だいたい何を触ったか」だけでよい。
---@param files string[] 表示用の相対パス一覧
---@return string
function M._summary_line(files)
  local NAMED = 3
  local shown = {}
  for i = 1, math.min(#files, NAMED) do
    table.insert(shown, files[i])
  end

  local line = string.format("%d %s changed: %s", #files, #files == 1 and "file" or "files", table.concat(shown, ", "))
  if #files > NAMED then
    line = line .. string.format(", +%d more", #files - NAMED)
  end
  return line
end

---変更ファイル一覧とpatchをチャットに書き出す
---
---2つのdiff経路（git snapshot / request_diff）の共通の出口。どちらも「repoルート相対の
---表示用パス」「絶対パス」「patch本文」の3つに畳んでからここに来る。
---@param callbacks Vibing.ChatCallbacks
---@param base_dir string patch内パスの基準ディレクトリ（絶対パス）
---@param files string[] 表示用の相対パス一覧
---@param abs_files string[] バッファリロード用の絶対パス一覧
---@param patch_content string|nil patch本文
---@param turn_id string|nil patchファイル名に使うターンID
function M._emit_diff_output(callbacks, base_dir, files, abs_files, patch_content, turn_id)
  if #files > 0 then
    BufferReload.reload_files(abs_files)
    local chat_bufnr = callbacks.get_bufnr and callbacks.get_bufnr()
    pcall(require("vibing.integrations.pile_worktree_groups").add_files, chat_bufnr, abs_files)
    callbacks.append_chunk("\n\n### Modified Files\n\n" .. M._summary_line(files) .. "\n")
  end

  if patch_content then
    local patch_dir = base_dir .. "/.vibing/diffs"
    Fs.ensure_dir(patch_dir)
    local suffix = tostring(turn_id or ""):gsub("%W", ""):sub(-6)
    local patch_path = string.format("%s/%s_%s.diff", patch_dir, os.date("%Y%m%d_%H%M%S"), suffix)
    local f = io.open(patch_path, "w")
    if f then
      f:write(patch_content)
      f:close()
      -- HTMLコメントではなく素の行で出す。patchはこれから前面に出る扱いなので、
      -- 読み手に見えている必要がある。旧形式の `<!-- patch: ... -->` も読めるままにしてある
      callbacks.append_chunk("\nDiff: " .. patch_path .. "\n")
    else
      vim.notify("[vibing] Failed to write diff file: " .. patch_path, vim.log.levels.WARN)
    end
  end

  vim.schedule(function()
    callbacks.add_user_section()
  end)
end

---ツリースナップショット差分（主経路）のModified Files出力とpatch生成
---
---request_diffと違い、Bashで書き換えられたファイルもここに載る。差分は
---「リクエスト前のツリー」と「今のツリー」の2つのgitオブジェクトの比較なので、
---どのツールが変更したかを一切知らなくてよい。
---@param callbacks Vibing.ChatCallbacks
---@param turn_id string|nil リクエストのターンID
---@param modified_file_paths table<string, boolean> ツールイベントで検知した変更ファイル
---@return boolean handled 差分を出力できたか。falseなら何も書いていないので、呼び出し側が
---  request_diff にフォールバックする（「変更が無かった」ではなく「取れなかった」の意味）
function M._finalize_snapshot_diff(callbacks, turn_id, modified_file_paths)
  local GitSnapshot = require("vibing.core.utils.git_snapshot")

  local base_dir = GitSnapshot.get_root(turn_id) or vim.fn.getcwd()
  local files, abs_files, patch_content, ok, extra_only = GitSnapshot.generate(turn_id, modified_file_paths)
  GitSnapshot.clear(turn_id)

  if not ok then
    return false
  end

  patch_content = M._supplement_ignored_files(turn_id, base_dir, patch_content, extra_only or {})

  M._emit_diff_output(callbacks, base_dir, files, abs_files, patch_content, turn_id)
  return true
end

---ツリー差分に現れなかった変更ファイル（`.gitignore` 対象など）のpatchを退避から補う
---
---`git add -A` も `git diff` も gitignore 対象を拾わないので、そこで作業したターンは主経路の
---patchが空になる（#735）。だがツールイベントで名前が出ているファイルは request_diff が
---PreToolUseで内容を退避している集合と同じなので、退避が捨てられる前にhunkを合成して
---patchに継ぎ足す。呼び出し側の `RequestDiff.clear()`（_handle_response）より前＝この
---finalizeの中で呼ぶこと。
---
---退避が無く合成できなかったファイル（Bash由来・codexのapply_patchなど）は、一覧に載るのに
---patchが無い＝「静かに消える」形になるので、黙らず通知する。
---@param turn_id string|nil リクエストのターンID
---@param base_dir string patch内パスの基準ディレクトリ（絶対パス）
---@param patch_content string|nil スナップショット経路のpatch本文
---@param extra_only string[] ツリー差分に現れなかった変更ファイルの絶対パス
---@return string|nil patch_content 合成分を継ぎ足したpatch本文
function M._supplement_ignored_files(turn_id, base_dir, patch_content, extra_only)
  if #extra_only == 0 then
    return patch_content
  end

  local RequestDiff = require("vibing.core.utils.request_diff")
  local sections, resolved = RequestDiff.sections_for(turn_id, base_dir, extra_only)

  if #sections > 0 then
    local body = table.concat(sections, "\n") .. "\n"
    if patch_content then
      patch_content = patch_content .. body
    else
      -- 主経路のpatchと同じ先頭行（patch_viewerのbase解決に使われる）
      patch_content = string.format("# vibing-request-diff base: %s\n%s", base_dir, body)
    end
  end

  local missing = {}
  local prefix = base_dir .. "/"
  for _, abs in ipairs(extra_only) do
    if not resolved[abs] then
      table.insert(missing, abs:sub(1, #prefix) == prefix and abs:sub(#prefix + 1) or abs)
    end
  end
  if #missing > 0 then
    vim.notify(
      string.format(
        "[vibing] No patch could be generated for: %s. "
          .. "The file(s) are outside the git tree and no PreToolUse backup exists; "
          .. "the changes themselves are still on disk.",
        table.concat(missing, ", ")
      ),
      vim.log.levels.WARN
    )
  end

  return patch_content
end

---リクエスト単位diff（フォールバック経路）のModified Files出力とpatch生成
---git管理外のworking_dirと、同じworktreeで並行実行中のターンで使う。
---@param callbacks Vibing.ChatCallbacks
---@param turn_id string|nil リクエストのターンID
---@param modified_file_paths table<string, boolean> ツールイベントで検知した変更ファイル
function M._finalize_request_diff(callbacks, turn_id, modified_file_paths)
  local RequestDiff = require("vibing.core.utils.request_diff")
  local Git = require("vibing.core.utils.git")

  local session_cwd = callbacks.get_cwd and callbacks.get_cwd() or nil
  local base_dir = session_cwd or Git.get_root(nil) or vim.fn.getcwd()
  base_dir = vim.fn.fnamemodify(base_dir, ":p"):gsub("/$", "")

  local files, abs_files, patch_content = RequestDiff.generate(turn_id, base_dir, modified_file_paths)
  RequestDiff.clear(turn_id)

  M._emit_diff_output(callbacks, base_dir, files, abs_files, patch_content, turn_id)
end

---廃止されたfrontmatterキーを一度だけ警告する
---
---`mote_dirs` / `mote_cwd` は削除されたmote統合の設定で、今はどこからも読まれない。
---executeは1通ごとに走るので、warned_modesと同じく現れたキーの組み合わせごとに「一度だけ」
---出す。送信のたびに同じ警告を出さないための措置。
---@type table<string, boolean>
local warned_removed_frontmatter = {}

---テスト用: 警告済み集合をリセットする
function M._reset_removed_frontmatter_warnings()
  warned_removed_frontmatter = {}
end

---@param frontmatter table|nil
function M._warn_removed_frontmatter(frontmatter)
  if type(frontmatter) ~= "table" then
    return
  end
  local found = {}
  for _, key in ipairs({ "mote_dirs", "mote_cwd" }) do
    if frontmatter[key] ~= nil then
      table.insert(found, key)
    end
  end
  if #found == 0 then
    return
  end

  local shown = table.concat(found, ", ")
  if warned_removed_frontmatter[shown] then
    return
  end
  warned_removed_frontmatter[shown] = true
  vim.notify(
    string.format(
      "[vibing] Frontmatter '%s' is no longer used and can be removed — diffs now come from a git tree snapshot of the working directory, which also catches Bash-driven changes.",
      shown
    ),
    vim.log.levels.WARN
  )
end

---フロントマターのagentフィールドに基づいてアダプターを解決
---@param default_adapter table デフォルトアダプター（init.luaで初期化されたもの）
---@param callbacks Vibing.ChatCallbacks
---@param config table
---@return table adapter
function M._resolve_adapter(default_adapter, callbacks, config)
  local Modes = require("vibing.core.constants.modes")
  local adapter_factory = require("vibing.infrastructure.adapter.factory")
  local frontmatter = callbacks.parse_frontmatter()
  local agent_type = frontmatter and frontmatter.agent

  if not agent_type then
    return default_adapter
  end

  if not Modes.is_valid_agent(agent_type) then
    vim.notify(
      string.format("[vibing] Invalid agent '%s' in frontmatter; using default adapter", tostring(agent_type)),
      vim.log.levels.WARN
    )
    return default_adapter
  end

  if default_adapter and default_adapter.name == adapter_factory.adapter_name(agent_type) then
    return default_adapter
  end

  return adapter_factory.create(agent_type, config)
end

return M
