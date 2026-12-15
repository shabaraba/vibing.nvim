local SendMessage = require("vibing.application.chat.send_message")
local Fs = require("vibing.core.utils.fs")

describe("send_message", function()
  describe("execute", function()
    it("propagates the sending chat buffer's number to the adapter opts", function()
      local buf = vim.api.nvim_create_buf(false, true)
      local file_path = vim.fn.tempname() .. ".md"
      vim.api.nvim_buf_set_name(buf, file_path)

      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "test-session"
        end,
        parse_frontmatter = function()
          return {}
        end,
        extract_conversation = function()
          return {}
        end,
        update_filename_from_message = function(_) end,
        start_response = function() end,
        get_session_allow = function()
          return {}
        end,
        get_session_deny = function()
          return {}
        end,
        add_user_section = function() end,
      }

      local captured = {}
      local adapter = {
        supports = function(_, _feature)
          return false
        end,
        execute = function(_, prompt, opts)
          captured.opts = opts
          captured.prompt = prompt
          return { content = "ok" }
        end,
      }

      SendMessage.execute(adapter, callbacks, "hello", {})

      assert.is_not_nil(captured.opts)
      assert.equals(buf, captured.opts.chat_bufnr)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    -- `/profile default` is how a narrowed chat is taken back into ordinary use, and it only works
    -- if the profile is read from the frontmatter on every send rather than fixed at creation.
    it("passes the frontmatter profile through on every send, so switching it takes effect", function()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".md")
      local frontmatter = { profile = "focused" }
      local captured = {}

      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "test-session"
        end,
        parse_frontmatter = function()
          return frontmatter
        end,
        extract_conversation = function()
          return {}
        end,
        update_filename_from_message = function(_) end,
        start_response = function() end,
        get_session_allow = function()
          return {}
        end,
        get_session_deny = function()
          return {}
        end,
        add_user_section = function() end,
      }
      local adapter = {
        supports = function()
          return false
        end,
        execute = function(_, _, opts)
          table.insert(captured, opts.profile)
          return { content = "ok" }
        end,
      }

      SendMessage.execute(adapter, callbacks, "first", {})
      frontmatter.profile = "default"
      SendMessage.execute(adapter, callbacks, "second", {})

      assert.same({ "focused", "default" }, captured)
      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    -- The renderer hands every chunk over from inside a `vim.schedule`, and the adapter reports the
    -- turn's end from the line that follows the last chunk. A chunk that takes one more hop than the
    -- response lands under `### Tokens` and the next `## User`, and the question block is looked for
    -- before the reply has finished arriving.
    it("writes the last chunk of the reply before handling the turn's end", function()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".md")
      local order = {}

      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "test-session"
        end,
        parse_frontmatter = function()
          return {}
        end,
        extract_conversation = function()
          return {}
        end,
        update_filename_from_message = function(_) end,
        start_response = function() end,
        get_session_allow = function()
          return {}
        end,
        get_session_deny = function()
          return {}
        end,
        add_user_section = function() end,
        clear_sending = function() end,
        update_session_id = function(_) end,
        append_chunk = function(chunk)
          table.insert(order, chunk)
        end,
        take_question_block = function()
          table.insert(order, "<turn end>")
        end,
      }
      local adapter = {
        supports = function(_, feature)
          return feature == "streaming"
        end,
        stream = function(_, _, _, on_chunk, on_done)
          vim.schedule(function()
            on_chunk("tail of the reply")
          end)
          on_done({ content = "ok" })
          return "turn-1", "process-1"
        end,
      }

      SendMessage.execute(adapter, callbacks, "hello", {})
      vim.wait(1000, function()
        return vim.tbl_contains(order, "<turn end>") and vim.tbl_contains(order, "tail of the reply")
      end)

      assert.same({ "tail of the reply", "<turn end>" }, order)
      vim.api.nvim_buf_delete(buf, { force = true })
    end)
  end)

  describe("_handle_response", function()
    local PendingResume = require("vibing.infrastructure.storage.pending_resume")
    local LimitState = require("vibing.infrastructure.storage.limit_state")
    local tmp_root

    before_each(function()
      tmp_root = vim.fn.tempname()
      vim.fn.mkdir(tmp_root, "p")
      LimitState.clear_cache()
    end)

    after_each(function()
      if tmp_root then
        vim.fn.delete(tmp_root, "rf")
      end
    end)

    --- Run one turn through `_handle_response`, against a real, named scratch buffer.
    ---@param response table What the adapter produced: `{ content }`, `{ error }`, ...
    ---@param opts { adapter_name: string|nil, before: fun(chat_path: string)|nil }|nil
    ---  `adapter_name` is the adapter instance's `name` ("claude_cli", "codex_cli", ...), which is
    ---  how the handler tells which backend ran. `before` seeds a store once the chat's path is
    ---  known but before the turn runs.
    ---@return string chat_path The buffer's name, which is the key both stores use.
    ---@return string[] appended chunks written to the chat buffer
    ---@return boolean marked_error whether the turn was recorded as having ended in an error
    ---@return boolean marked_parked whether the turn was recorded as parked to resume by itself
    local function handle_turn(response, opts)
      opts = opts or {}
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, tmp_root .. "/chat.md")
      -- _handle_response keys the stores by the buffer's name, and Neovim resolves that (on macOS
      -- /var is a symlink to /private/var), so anything seeded here has to use the resolved one.
      local chat_path = vim.api.nvim_buf_get_name(buf)
      if opts.before then
        opts.before(chat_path)
      end

      local appended = {}
      local marked_error = false
      local marked_parked = false
      local callbacks = {
        mark_turn_error = function()
          marked_error = true
        end,
        mark_parked_on_limit = function()
          marked_parked = true
        end,
        take_question_block = function()
          table.insert(appended, "<question block taken>")
        end,
        render_queued_prompts = function(queued)
          -- The callback runs on every successful turn; only a turn that actually queued
          -- something may change `appended`, or the ordering assertions below shift.
          if queued then
            table.insert(appended, "<queued prompts rendered>")
          end
        end,
        clear_sending = function() end,
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return nil
        end,
        update_session_id = function(_) end,
        append_chunk = function(chunk)
          table.insert(appended, chunk)
        end,
        add_user_section = function() end,
      }
      local adapter = {
        name = opts.adapter_name,
        supports = function(_, _feature)
          return false
        end,
      }

      SendMessage._handle_response(response, callbacks, adapter, {}, {}, "do the thing")

      vim.api.nvim_buf_delete(buf, { force = true })
      return chat_path, appended, marked_error, marked_parked
    end

    describe("recording why the turn stopped", function()
      -- `chat_status` reports this as `error`, and `completion_notifier` treats that as a stop
      -- worth waking the parent for. Anything that is really still *waiting* must stay out of it.

      it("marks a turn that ended with an ordinary error", function()
        local _, _, marked_error = handle_turn({ error = "boom" })

        assert.is_true(marked_error)
      end)

      it("does not mark a turn the usage limit rejected", function()
        -- The limit branch has already parked this turn (scheduled send or auto-resume), so it is
        -- a "waiting" state, not a failure. `response.error` still carries the limit text —
        -- `RateLimit.merge` reads it and does not clear it — so without the guard every parked
        -- turn reports `error` and the orchestrator reads a healthy worker as failed.
        local _, _, marked_error = handle_turn({
          error = "Claude AI usage limit reached",
          _rate_limit_info = { rejected = true, resets_at = os.time() + 3600 },
        })

        assert.is_false(marked_error)
      end)

      it("does not mark a turn that was cancelled to ask or to request approval", function()
        local _, _, marked_error = handle_turn({ error = "Cancelled", _cancelled = true })

        assert.is_false(marked_error)
      end)

      describe("parked on a usage limit", function()
        -- `completion_notifier` holds a parked stop instead of consuming the parent's
        -- subscription, so the mark must mean "a restart is armed", not merely "a limit was hit".
        local Config = require("vibing.config")
        local AutoResume = require("vibing.application.chat.auto_resume")
        local original_get
        local limited = {
          error = "Claude AI usage limit reached",
          _rate_limit_info = { rejected = true, resets_at = os.time() + 3600 },
        }

        ---@param resume_enabled boolean
        local function stub_config(resume_enabled)
          Config.get = function()
            return { automation = { limits = { resume = { enabled = resume_enabled, max_retries = 1 } } } }
          end
        end

        before_each(function()
          original_get = Config.get
        end)

        after_each(function()
          Config.get = original_get
        end)

        it("is marked when auto-resume armed a restart", function()
          stub_config(true)

          local chat_path, _, _, marked_parked = handle_turn(limited)
          AutoResume.cancel(chat_path)

          assert.is_true(marked_parked)
        end)

        it("is not marked when nothing will restart the chat", function()
          stub_config(false)

          local _, _, _, marked_parked = handle_turn(limited)

          assert.is_false(marked_parked)
        end)

        it("is not marked for an ordinary error", function()
          stub_config(true)

          local _, _, _, marked_parked = handle_turn({ error = "boom" })

          assert.is_false(marked_parked)
        end)
      end)
    end)

    describe("a question the turn ended on", function()
      -- The model asks by ending its reply with a ```vibing-question block
      -- (`question_block.lua`), and the block is recognised only as the last thing the turn wrote.

      it("is looked for on a turn that succeeded", function()
        local _, appended = handle_turn({ content = "ok" })

        assert.same({ "<question block taken>" }, vim.tbl_filter(function(chunk)
          return chunk == "<question block taken>"
        end, appended))
      end)

      it("is looked for before anything is appended after the reply", function()
        -- `### Tokens` and `### Modified Files` go under the assistant's text; looked for after
        -- them, the block is no longer the last thing written and is never found.
        local _, appended = handle_turn({ content = "ok" })

        assert.equals("<question block taken>", appended[1], vim.inspect(appended))
      end)

      it("is not looked for on a turn that failed", function()
        local _, appended = handle_turn({ error = "boom" })

        assert.is_false(vim.tbl_contains(appended, "<question block taken>"))
      end)
    end)

    describe("the queue the prompt tools filled", function()
      -- `nvim_ask_question` / `nvim_request_approval` queue on the turn; `cli_adapter.finish`
      -- carries the queue on the response, because it takes it before closing the turn entry.

      it("is rendered on a turn that succeeded", function()
        local _, appended = handle_turn({ content = "ok", _queued_prompts = { { kind = "question" } } })

        assert.is_true(vim.tbl_contains(appended, "<queued prompts rendered>"))
      end)

      it("is rendered before anything is appended after the reply", function()
        local _, appended = handle_turn({ content = "ok", _queued_prompts = { { kind = "question" } } })

        assert.equals("<question block taken>", appended[1], vim.inspect(appended))
        assert.equals("<queued prompts rendered>", appended[2], vim.inspect(appended))
      end)

      it("is not rendered on a turn that failed", function()
        local _, appended = handle_turn({ error = "boom", _queued_prompts = { { kind = "question" } } })

        assert.is_false(vim.tbl_contains(appended, "<queued prompts rendered>"))
      end)
    end)

    describe("pending-entry cleanup", function()
      --- Store `entry` for a chat, then run a turn on it that ends with a plain error: not a usage
      --- limit, not a success.
      ---@param entry table Pending entry; its chat_file_path is filled in here.
      ---@return string chat_path The key the entry was stored under.
      local function handle_errored_turn(entry)
        return handle_turn({ error = "stream closed" }, {
          before = function(chat_path)
            entry.chat_file_path = chat_path
            PendingResume.put(entry)
          end,
        })
      end

      it("drops a scheduled entry when the turn ends in a non-limit error", function()
        -- A scheduled request has no stored body — it sends whatever sits in the unsent `## User`
        -- section when it fires. This turn already consumed that section, so an entry outliving it
        -- would later send whatever landed there next (a half-typed follow-up, an approval or
        -- AskUserQuestion option block). Only a *successful* turn used to clear it.
        local chat_path = handle_errored_turn({
          kind = "scheduled",
          resets_at = os.time() + 7200,
          retry_count = 0,
          recorded_at = os.time(),
          state = "waiting",
        })

        assert.is_nil(PendingResume.get(chat_path))
      end)

      it("keeps an auto_resume entry when the turn ends in a non-limit error", function()
        -- The auto_resume contract is untouched: its budget only moves when a limit is observed,
        -- and an errored turn is no evidence the limit lifted.
        local chat_path = handle_errored_turn({
          kind = "auto_resume",
          resets_at = os.time() + 7200,
          retry_count = 1,
          recorded_at = os.time(),
          state = "waiting",
        })

        local entry = PendingResume.get(chat_path)
        assert.is_not_nil(entry)
        assert.equals("waiting", entry.state)
        assert.equals(1, entry.retry_count)

        PendingResume.remove(chat_path)
      end)
    end)

    describe("usage-limit record scoping", function()
      --- Run a successful turn on `adapter_name` against a chat whose project already has a
      --- claude limit on record. Seeding goes through `before` so the record lands in the same
      --- directory the handler resolves — seeding under the unresolved `tmp_root` would leave
      --- both assertions below passing against an empty store.
      ---@param adapter_name string
      ---@return string chat_dir
      local function succeed_under_claude_limit(adapter_name)
        local chat_path = handle_turn({ content = "ok" }, {
          adapter_name = adapter_name,
          before = function(path)
            local dir = vim.fn.fnamemodify(path, ":h")
            LimitState.record({ resets_at = os.time() + 3600 }, dir, "claude")
            assert.is_not_nil(LimitState.get_active(dir, "claude"), "fixture failed to seed the limit")
          end,
        })
        return vim.fn.fnamemodify(chat_path, ":h")
      end

      it("keeps a claude limit on record when a codex turn succeeds", function()
        -- A codex request getting through is no evidence Anthropic's plan limit lifted. Clearing
        -- it would send the next claude message straight into the rejection it was parked to
        -- avoid.
        local chat_dir = succeed_under_claude_limit("codex_cli")

        assert.is_not_nil(LimitState.get_active(chat_dir, "claude"))
      end)

      it("clears the claude limit when a claude turn succeeds", function()
        local chat_dir = succeed_under_claude_limit("claude_cli")

        assert.is_nil(LimitState.load(chat_dir))
      end)
    end)

    it("does not render an explicit cancellation as a chat error", function()
      local _, appended = handle_turn({ error = "Cancelled", _cancelled = true, _turn_id = "h-cancel" })

      assert.is_nil(table.concat(appended, ""):find("**Error:** Cancelled", 1, true))
    end)

    describe("staleness against a turn abandoned by this chat alone", function()
      -- `ChatBuffer:abandon_turn` folds a turn locally when nothing could actually be stopped
      -- (the resident process was merely idle between turns). It clears `_current_turn_id` back
      -- to nil, but the real completion for that same turn is still queued behind the transport's
      -- own `vim.schedule` and arrives later. `get_turn_id() == nil` at that point must not read
      -- the same as "no turn has ever been sent" -- that reading let the late completion redraw
      -- the already-folded turn a second time.
      local function handle_with_turn_state(response, current_turn_id, abandoned_turn_id)
        local buf = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_name(buf, tmp_root .. "/staleness-" .. tostring(math.random(1e9)) .. ".md")

        local add_user_section_calls = 0
        local callbacks = {
          mark_turn_error = function() end,
          clear_sending = function() end,
          get_bufnr = function()
            return buf
          end,
          get_session_id = function()
            return nil
          end,
          update_session_id = function(_) end,
          append_chunk = function(_) end,
          add_user_section = function()
            add_user_section_calls = add_user_section_calls + 1
          end,
          get_turn_id = function()
            return current_turn_id
          end,
          get_abandoned_turn_id = function()
            return abandoned_turn_id
          end,
        }
        local adapter = {
          supports = function(_, _feature)
            return false
          end,
        }

        SendMessage._handle_response(response, callbacks, adapter, {}, {}, "hi")

        vim.api.nvim_buf_delete(buf, { force = true })
        return add_user_section_calls
      end

      it("discards a late completion for the turn this chat already abandoned", function()
        local calls = handle_with_turn_state({ content = "late", _turn_id = "abandoned-turn" }, nil, "abandoned-turn")

        assert.equals(0, calls)
      end)

      it("still processes a response with no current turn id when it is not the abandoned one", function()
        local calls = handle_with_turn_state({ content = "ok", _turn_id = "turn-1" }, nil, "some-other-turn")

        assert.equals(1, calls)
      end)
    end)
  end)

  describe("_finalize_snapshot_diff", function()
    -- スナップショット経路が差分を出せなかったとき、呼び出し側は request_diff に退避できないと
    -- いけない。そのため「出力した」か「取れなかった」かを戻り値で返す契約になっている。
    local original

    local function stub_git_snapshot(generate, root)
      original = package.loaded["vibing.core.utils.git_snapshot"]
      package.loaded["vibing.core.utils.git_snapshot"] = {
        get_root = function()
          return root or "/repo"
        end,
        generate = generate,
        clear = function() end,
      }
    end

    after_each(function()
      package.loaded["vibing.core.utils.git_snapshot"] = original
      original = nil
    end)

    ---@return table appended append_chunkで書かれた断片
    ---@return table state add_user_sectionが呼ばれたか
    local function callbacks_recording(appended, state)
      return {
        append_chunk = function(chunk)
          table.insert(appended, chunk)
        end,
        add_user_section = function()
          state.user_section = true
        end,
        get_cwd = function()
          return nil
        end,
      }
    end

    it("reports failure and writes nothing when the snapshot could not be taken", function()
      stub_git_snapshot(function()
        return {}, {}, nil, false
      end)
      local appended, state = {}, {}

      local handled =
        SendMessage._finalize_snapshot_diff(callbacks_recording(appended, state), "h1", {})

      assert.is_false(handled)
      assert.same({}, appended)
      assert.is_nil(state.user_section)
    end)

    it("reports success for a turn that genuinely changed nothing", function()
      -- 「変更なし」は失敗ではない。ここでフォールバックすると二重に出力してしまう
      stub_git_snapshot(function()
        return {}, {}, nil, true
      end)
      local appended, state = {}, {}

      local handled =
        SendMessage._finalize_snapshot_diff(callbacks_recording(appended, state), "h2", {})

      assert.is_true(handled)
      assert.same({}, appended)
    end)

    it("writes the file list when the snapshot succeeded", function()
      stub_git_snapshot(function()
        return { "src/a.lua" }, { "/repo/src/a.lua" }, nil, true
      end)
      local appended, state = {}, {}

      local handled =
        SendMessage._finalize_snapshot_diff(callbacks_recording(appended, state), "h3", {})

      assert.is_true(handled)
      assert.is_truthy(table.concat(appended, ""):find("src/a.lua", 1, true))
    end)

    it("mixes a synthesized section for a gitignored file into the written patch", function()
      -- gitignore対象のファイルはツリー差分に現れない（#735）。extra_only として返ってきた
      -- 分を request_diff の退避から合成し、このターンのpatchファイルに載せる
      local RequestDiff = require("vibing.core.utils.request_diff")
      local root = vim.fn.fnamemodify(vim.fn.tempname(), ":p"):gsub("/$", "")
      vim.fn.mkdir(root .. "/ignored", "p")
      local file = root .. "/ignored/out.txt"
      local f = assert(io.open(file, "w"))
      f:write("before\n")
      f:close()
      RequestDiff.capture("h4", "Edit", { file_path = file })
      f = assert(io.open(file, "w"))
      f:write("after\n")
      f:close()

      stub_git_snapshot(function()
        return { "ignored/out.txt" }, { file }, nil, true, { file }
      end, root)
      local appended, state = {}, {}

      local handled =
        SendMessage._finalize_snapshot_diff(callbacks_recording(appended, state), "h4", {})
      RequestDiff.clear("h4")

      assert.is_true(handled)
      local out = table.concat(appended, "")
      -- patch行の形は `patch_finder` が唯一の読み手。ここで別に書くと両者が黙ってずれる
      local PatchFinder = require("vibing.presentation.chat.modules.patch_finder")
      local patch_path
      for _, line in ipairs(vim.split(out, "\n", { plain = true })) do
        patch_path = patch_path or PatchFinder.parse_patch_line(line)
      end
      assert.is_truthy(out:match("\nDiff: "), out)
      assert.is_truthy(patch_path:find(root .. "/.vibing/diffs/", 1, true), patch_path)
      assert.is_truthy(patch_path:match("%.diff$"), patch_path)
      assert.equals(0, vim.fn.isdirectory(root .. "/.vibing/patches"))
      local pf = assert(io.open(patch_path, "r"))
      local content = pf:read("*a")
      pf:close()
      assert.is_truthy(content:find("diff --git a/ignored/out.txt b/ignored/out.txt", 1, true))
      assert.is_truthy(content:find("+after", 1, true))
      vim.fn.delete(root, "rf")
    end)
  end)

  describe("_supplement_ignored_files", function()
    -- ツリー差分に現れなかった extra_paths 由来のファイル（#735）の扱い。退避があれば
    -- hunkを合成してpatchに継ぎ足し、退避も無ければ「patchが無い」ことを通知する
    local RequestDiff = require("vibing.core.utils.request_diff")
    local tmp_dir
    local messages
    local original_notify

    local function write(path, content)
      Fs.ensure_dir(vim.fn.fnamemodify(path, ":h"))
      local f = assert(io.open(path, "w"))
      f:write(content)
      f:close()
    end

    before_each(function()
      tmp_dir = vim.fn.fnamemodify(vim.fn.tempname(), ":p"):gsub("/$", "")
      vim.fn.mkdir(tmp_dir, "p")
      messages = {}
      original_notify = vim.notify
      vim.notify = function(msg, level)
        table.insert(messages, { msg = msg, level = level })
      end
    end)

    after_each(function()
      vim.notify = original_notify
      vim.fn.delete(tmp_dir, "rf")
    end)

    it("builds a patch from the backup when the snapshot produced none", function()
      local file = tmp_dir .. "/ignored/gen.txt"
      write(file, "before\n")
      RequestDiff.capture("h-sup1", "Edit", { file_path = file })
      write(file, "after\n")

      local patch = SendMessage._supplement_ignored_files("h-sup1", tmp_dir, nil, { file })
      RequestDiff.clear("h-sup1")

      assert.is_truthy(patch)
      assert.equals("# vibing-request-diff base: " .. tmp_dir, patch:match("^[^\n]+"))
      assert.is_truthy(patch:find("+after", 1, true))
      assert.equals(0, #messages)
    end)

    it("appends after the snapshot patch when both exist", function()
      local file = tmp_dir .. "/ignored/gen.txt"
      write(file, "before\n")
      RequestDiff.capture("h-sup2", "Edit", { file_path = file })
      write(file, "after\n")

      local head = "# vibing-request-diff base: "
        .. tmp_dir
        .. "\ndiff --git a/tracked.txt b/tracked.txt\n--- a/tracked.txt\n+++ b/tracked.txt\n@@ -1 +1 @@\n-x\n+y\n"
      local patch = SendMessage._supplement_ignored_files("h-sup2", tmp_dir, head, { file })
      RequestDiff.clear("h-sup2")

      local tracked_pos = patch:find("a/tracked.txt", 1, true)
      local ignored_pos = patch:find("a/ignored/gen.txt", 1, true)
      assert.is_truthy(tracked_pos)
      assert.is_truthy(ignored_pos)
      assert.is_true(tracked_pos < ignored_pos)
    end)

    it("warns for a listed file whose changes exist nowhere", function()
      -- Bash由来・codexのapply_patch由来の変更は退避が無く合成できない。黙って流すと
      -- 「一覧に載るのにpatchが無い」が warning すら無しに再発する
      local file = tmp_dir .. "/ignored/bash.txt"
      write(file, "x\n")

      local patch = SendMessage._supplement_ignored_files("h-sup3", tmp_dir, nil, { file })

      assert.is_nil(patch)
      assert.equals(1, #messages)
      assert.equals(vim.log.levels.WARN, messages[1].level)
      assert.is_truthy(messages[1].msg:find("ignored/bash.txt", 1, true))
    end)

    it("passes the patch through untouched when the tree diff covered everything", function()
      local patch = SendMessage._supplement_ignored_files("h-sup4", tmp_dir, "existing", {})

      assert.equals("existing", patch)
      assert.equals(0, #messages)
    end)
  end)

  describe("a turn whose snapshot could not be read", function()
    -- スナップショットが取れず、ツールイベントも無いターンは、退避先が両方とも空になる。
    -- Bashだけで完結したターンではこれが起こりうる。そのままだと「変更なし」と区別が
    -- つかない = Bash由来の変更が黙って消える。この仕組みが無くそうとしている失敗そのもの。
    local original_git_snapshot
    local messages
    local original_notify

    before_each(function()
      messages = {}
      original_notify = vim.notify
      vim.notify = function(msg, level)
        table.insert(messages, { msg = msg, level = level })
      end
    end)

    after_each(function()
      vim.notify = original_notify
      package.loaded["vibing.core.utils.git_snapshot"] = original_git_snapshot
      original_git_snapshot = nil
    end)

    ---@param generate_ok boolean generate が差分を取れたと答えるか
    ---@param root string|nil ベースラインを取れた worktree ルート（nilなら経路に乗らない）
    local function run_turn(generate_ok, root)
      original_git_snapshot = package.loaded["vibing.core.utils.git_snapshot"]
      package.loaded["vibing.core.utils.git_snapshot"] = {
        get_root = function()
          return root
        end,
        had_overlap = function()
          return false
        end,
        worktree_root = function()
          return root
        end,
        generate = function()
          return {}, {}, nil, generate_ok
        end,
        clear = function() end,
      }

      local buf = vim.api.nvim_create_buf(false, true)
      local callbacks = {
        clear_sending = function() end,
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return nil
        end,
        update_session_id = function(_) end,
        append_chunk = function(_) end,
        add_user_section = function() end,
        get_cwd = function()
          return nil
        end,
      }
      local adapter = {
        supports = function(_, _feature)
          return false
        end,
      }

      SendMessage._handle_response({ content = "done" }, callbacks, adapter, {}, {}, "msg")
      vim.api.nvim_buf_delete(buf, { force = true })
    end

    it("warns rather than reading as an unchanged turn", function()
      run_turn(false, "/repo")

      assert.equals(1, #messages)
      assert.equals(vim.log.levels.WARN, messages[1].level)
      assert.is_truthy(messages[1].msg:find("snapshot failed", 1, true))
    end)

    it("stays quiet for a turn that genuinely changed nothing", function()
      run_turn(true, "/repo")

      assert.equals(0, #messages)
    end)

    it("stays quiet when the snapshot path was never taken", function()
      -- git管理外のworking_dir。スナップショットを試してすらいないので、警告する材料が無い
      run_turn(false, nil)

      assert.equals(0, #messages)
    end)
  end)

  describe("choosing between the snapshot and the fallback", function()
    -- 経路選択は2つの重なり信号の **OR** で、どちらの信号も単体では
    -- git_snapshot_spec / turn_registry_spec 側で手厚くテストされている。
    -- テストが無かったのは、その2つを結ぶ send_message 側の条件式そのもの。
    -- ここを `and` に書き違えても条件を反転させても、他のspecは全部通ってしまう。
    local TurnRegistry = require("vibing.infrastructure.adapter.modules.turn_registry")

    local saved = {}
    local original_find
    local called

    ---@param opts { root: string|nil, had_overlap: boolean, other_stream: boolean }
    ---@return "snapshot"|"fallback"|"neither" どちらの generate が呼ばれたか
    local function route(opts)
      called = {}

      saved["vibing.core.utils.git_snapshot"] = package.loaded["vibing.core.utils.git_snapshot"]
      package.loaded["vibing.core.utils.git_snapshot"] = {
        get_root = function()
          return opts.root
        end,
        had_overlap = function()
          return opts.had_overlap
        end,
        worktree_root = function()
          return opts.root
        end,
        generate = function()
          called.snapshot = true
          -- 差分が取れた体で返す。取れなかった場合の分岐は別のdescribeが持っている
          return { "a.lua" }, { "/repo/a.lua" }, nil, true
        end,
        clear = function() end,
      }

      saved["vibing.core.utils.request_diff"] = package.loaded["vibing.core.utils.request_diff"]
      package.loaded["vibing.core.utils.request_diff"] = {
        generate = function()
          called.fallback = true
          return { "a.lua" }, { "/repo/a.lua" }, nil
        end,
        clear = function() end,
        capture = function() end,
      }

      -- TurnRegistry は send_message のトップレベルでrequireされている（upvalue）ので、
      -- package.loaded を差し替えても届かない。実物のテーブルの関数だけ差し替える
      original_find = TurnRegistry.find_other_writing_in
      TurnRegistry.find_other_writing_in = function()
        return opts.other_stream and { turn_id = "other" } or nil
      end

      local buf = vim.api.nvim_create_buf(false, true)
      local callbacks = {
        clear_sending = function() end,
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return nil
        end,
        update_session_id = function(_) end,
        append_chunk = function(_) end,
        add_user_section = function() end,
        get_cwd = function()
          return opts.root
        end,
      }
      local adapter = {
        supports = function(_, _feature)
          return false
        end,
      }

      -- ツールイベントが1件ある状態にする。フォールバック側はこれが空だと
      -- 「変更なし」分岐に落ちて generate まで届かない
      SendMessage._handle_response(
        { content = "done" },
        callbacks,
        adapter,
        {},
        { ["/repo/a.lua"] = true },
        "msg"
      )
      vim.api.nvim_buf_delete(buf, { force = true })

      if called.snapshot then
        return "snapshot"
      elseif called.fallback then
        return "fallback"
      end
      return "neither"
    end

    after_each(function()
      if original_find then
        TurnRegistry.find_other_writing_in = original_find
        original_find = nil
      end
      for name, module in pairs(saved) do
        package.loaded[name] = module
      end
      saved = {}
    end)

    it("takes the snapshot when neither signal reports an overlap", function()
      assert.equals(
        "snapshot",
        route({ root = "/repo", had_overlap = false, other_stream = false })
      )
    end)

    it("falls back when the baseline recorded an overlapping window", function()
      -- 相手が先に終わっていてレジストリには何も残っていない、という一番効く形
      assert.equals(
        "fallback",
        route({ root = "/repo", had_overlap = true, other_stream = false })
      )
    end)

    it("falls back when a stream without a baseline is writing in the same worktree", function()
      assert.equals(
        "fallback",
        route({ root = "/repo", had_overlap = false, other_stream = true })
      )
    end)

    it("falls back when both signals fire", function()
      assert.equals("fallback", route({ root = "/repo", had_overlap = true, other_stream = true }))
    end)

    it("falls back outside a git repository, without asking either signal", function()
      assert.equals("fallback", route({ root = nil, had_overlap = false, other_stream = false }))
    end)
  end)

  describe("_warn_removed_frontmatter", function()
    local messages
    local original_notify

    before_each(function()
      SendMessage._reset_removed_frontmatter_warnings()
      messages = {}
      original_notify = vim.notify
      vim.notify = function(msg, level)
        table.insert(messages, { msg = msg, level = level })
      end
    end)

    after_each(function()
      vim.notify = original_notify
      SendMessage._reset_removed_frontmatter_warnings()
    end)

    it("says nothing for frontmatter that carries no removed key", function()
      SendMessage._warn_removed_frontmatter({ model = "sonnet" })

      assert.equals(0, #messages)
    end)

    it("names every removed key it found, once", function()
      SendMessage._warn_removed_frontmatter({ mote_dirs = { "/repo" }, mote_cwd = "/repo" })
      SendMessage._warn_removed_frontmatter({ mote_dirs = { "/repo" }, mote_cwd = "/repo" })

      assert.equals(1, #messages)
      assert.is_truthy(messages[1].msg:find("mote_dirs", 1, true))
      assert.is_truthy(messages[1].msg:find("mote_cwd", 1, true))
      assert.equals(vim.log.levels.WARN, messages[1].level)
    end)

    it("tolerates a missing frontmatter table", function()
      SendMessage._warn_removed_frontmatter(nil)

      assert.equals(0, #messages)
    end)
  end)

  -- A turn and the CLI process serving it are two identities (#774). Under the oneshot transport
  -- they always exist in pairs, so every assertion here passes two **different** values: with one
  -- value the wiring below works by coincidence, and the coincidence is exactly what stops holding.
  describe("process and turn identity", function()
    local function chat_buffer()
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. ".md")
      return buf
    end

    --- The minimum `SendMessage.execute` needs, so an example states only what it is about.
    ---
    --- Hand-rolled per example, this table is where a new required callback breaks three tests at once
    --- and each of them reads as a failure of the feature under test rather than of its fixture.
    --- @param buf number
    --- @param overrides table? the one or two callbacks this example actually cares about
    local function execute_callbacks(buf, overrides)
      return vim.tbl_extend("force", {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return nil
        end,
        parse_frontmatter = function()
          return {}
        end,
        extract_conversation = function()
          return {}
        end,
        update_filename_from_message = function(_) end,
        start_response = function() end,
        get_session_allow = function()
          return {}
        end,
        get_session_deny = function()
          return {}
        end,
        add_user_section = function() end,
        set_turn_id = function(_) end,
        set_process_id = function(_) end,
      }, overrides or {})
    end

    it("records the turn for staleness and the process for cancelling, from one stream() call", function()
      -- `stream()` returns `(turn_id, process_id)`. Dropping the second value leaves
      -- `_current_process_id` nil, and `ChatBuffer:cancel_request()` then returns false without
      -- killing anything — a zombie CLI that no test would notice, because the guard is silent.
      local buf = chat_buffer()
      local recorded = {}
      local callbacks = execute_callbacks(buf, {
        get_session_id = function()
          return "sess"
        end,
        set_turn_id = function(id)
          recorded.turn_id = id
        end,
        set_process_id = function(id)
          recorded.process_id = id
        end,
      })
      local adapter = {
        supports = function(_, feature)
          return feature == "streaming"
        end,
        stream = function()
          return "turn-1", "process-1"
        end,
      }

      SendMessage.execute(adapter, callbacks, "hello", {})

      assert.equals("turn-1", recorded.turn_id)
      assert.equals("process-1", recorded.process_id)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    it("hands the adapter a way to wake this chat after its resident process is gone", function()
      -- #840's wire, and the one join between two halves that each pass on their own: the transport
      -- reports orphaned background subagents through this callback, and `outstanding_subagents`
      -- knows what to do with them, but with nothing installed here the feature is inert and both
      -- sides still go green. It is also the only callback on the opts that outlives its turn -- the
      -- process does -- so it has to name the chat by closure rather than by anything per turn.
      local buf = chat_buffer()
      local Outstanding = require("vibing.application.chat.outstanding_subagents")
      local original = Outstanding.wake_orphaned
      local woken = {}
      Outstanding.wake_orphaned = function(bufnr, unreported, recovered, process_killed)
        table.insert(woken, { bufnr = bufnr, unreported = unreported, recovered = recovered, killed = process_killed })
      end

      local callbacks = execute_callbacks(buf)
      local captured
      local adapter = {
        supports = function(_, feature)
          return feature == "streaming"
        end,
        stream = function(_, _prompt, opts)
          captured = opts
          return "turn-1", "process-1"
        end,
      }

      SendMessage.execute(adapter, callbacks, "hello", {})

      assert.is_function(captured.on_subagents_orphaned, "the adapter was given no way to report them")
      -- The fourth argument travels too: it is what decides whether the chat is told its subagents are
      -- explicitly killed or exited; saved answers remain useful on either route.
      captured.on_subagents_orphaned({ { task_id = "a1" } }, {}, true)

      Outstanding.wake_orphaned = original
      assert.same({ { bufnr = buf, unreported = { { task_id = "a1" } }, recovered = {}, killed = true } }, woken)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    it("reads the session back off the process that ran, not off the turn", function()
      -- A CLI session is something the process holds open; the next turn `--resume`s it. Asking the
      -- SessionManager for the *turn* answers nil on a resident process's second turn, and the chat
      -- silently starts a new conversation instead of continuing one.
      local buf = chat_buffer()
      local asked_for, stored
      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "old-session"
        end,
        get_cwd = function()
          return nil
        end,
        update_session_id = function(id)
          stored = id
        end,
        append_chunk = function(_) end,
        add_user_section = function() end,
      }
      local adapter = {
        supports = function(_, feature)
          return feature == "session"
        end,
        get_session_id = function(_, id)
          asked_for = id
          return id == "process-1" and "new-session" or nil
        end,
      }

      SendMessage._handle_response(
        { content = "done", _turn_id = "turn-1", _process_id = "process-1" },
        callbacks,
        adapter,
        {},
        {},
        "msg"
      )

      assert.equals("process-1", asked_for)
      assert.equals("new-session", stored)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    it("keeps the session of a stalled turn even when its error reads like a session error", function()
      local buf = chat_buffer()
      local updates = {}
      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "kept-session"
        end,
        get_cwd = function()
          return nil
        end,
        update_session_id = function(id)
          table.insert(updates, id == nil and "reset" or id)
        end,
        append_chunk = function(_) end,
        add_user_section = function() end,
      }
      local adapter = {
        supports = function()
          return false
        end,
      }

      SendMessage._handle_response(
        { content = "", error = "session went silent", _stalled = true, _turn_id = "turn-1" },
        callbacks,
        adapter,
        {},
        {},
        "msg"
      )

      assert.same({}, updates)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    -- プロバイダが1回のリクエストを拒否しただけ（`invalid_request_error`）でセッションIDを
    -- 捨てると、次のターンは会話の続きではなく新しいセッションになる。実際に Pi + Command
    -- Code で起きた: 400 の本文に `invalid` が含まれるという理由だけで、まだ再開できる
    -- セッションが破棄され、`/recall` で読み直す羽目になった。
    it("keeps the session when the provider rejects one request as invalid", function()
      local buf = chat_buffer()
      local updates = {}
      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "kept-session"
        end,
        get_cwd = function()
          return nil
        end,
        update_session_id = function(id)
          table.insert(updates, id == nil and "reset" or id)
        end,
        append_chunk = function(_) end,
        add_user_section = function() end,
      }
      local adapter = {
        supports = function()
          return false
        end,
      }

      SendMessage._handle_response(
        {
          content = "",
          error = '400 {"type":"error","error":{"type":"invalid_request_error",'
            .. '"message":"The provider rejected this request (type: invalid_request_error)."}}',
          _turn_id = "turn-1",
        },
        callbacks,
        adapter,
        {},
        {},
        "msg"
      )

      assert.same({}, updates)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)

    it("still resets the session when the backend loses it", function()
      local buf = chat_buffer()
      local updates = {}
      local callbacks = {
        get_bufnr = function()
          return buf
        end,
        get_session_id = function()
          return "lost-session"
        end,
        get_cwd = function()
          return nil
        end,
        update_session_id = function(id)
          table.insert(updates, id == nil and "reset" or id)
        end,
        append_chunk = function(_) end,
        add_user_section = function() end,
      }
      local adapter = {
        supports = function()
          return false
        end,
      }

      SendMessage._handle_response(
        { content = "", error = "No session found to resume.", _turn_id = "turn-1" },
        callbacks,
        adapter,
        {},
        {},
        "msg"
      )

      assert.same({ "reset" }, updates)

      vim.api.nvim_buf_delete(buf, { force = true })
    end)
  end)
end)
