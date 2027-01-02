-- 引き継ぎ状態（frontmatter の `handoff_state`）の増分更新。
--
-- 固定するのは結果の形ではなく契約: 正常終了した交換だけが反映されること、失敗時は
-- 前の状態が残ること、生成中の手編集・次ターンとの競合で最新状態を壊さないこと、
-- `/recall` へは状態＋未反映分だけを渡し、反映済みの交換を再送しないこと。

describe("handoff_state", function()
  local HandoffState = require("vibing.application.chat.handoff_state")
  local buffers = {}
  local original_prompt_loader

  local enabled_config = { chat = { handoff_state = { enabled = true } } }
  local disabled_config = { chat = { handoff_state = { enabled = false } } }

  local function default_lines()
    return {
      "---",
      "vibing.nvim: true",
      "---",
      "# Vibing Chat",
      "---",
      "## User",
      "draft",
    }
  end

  local function exchange(user, assistant)
    return {
      { role = "user", content = user },
      { role = "assistant", content = assistant },
    }
  end

  -- テーブルコンストラクタ中では途中の `unpack` は1値に切り詰められるため、交換の連結はこれを通す
  local function join_conversation(...)
    local conversation = {}
    for _, ex in ipairs({ ... }) do
      for _, message in ipairs(ex) do
        conversation[#conversation + 1] = message
      end
    end
    return conversation
  end

  ---スタブの ChatBuffer。バッファは実物（挿入・抽出が実経路を通る）で、
  ---会話と frontmatter だけを差し替える。`update_frontmatter` は渡されたテーブルへ
  ---実際に書き込むので、マーカーの前進をそのまま観測できる。
  local function chat_buffer(opts)
    opts = opts or {}
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, opts.lines or default_lines())
    buffers[#buffers + 1] = buf

    local frontmatter = opts.frontmatter or {}
    local cb = {
      buf = buf,
      frontmatter = frontmatter,
      conversation = opts.conversation or {},
      sending = opts.is_sending or false,
    }
    cb.is_sending = function()
      return cb.sending
    end
    cb.extract_conversation = function()
      return cb.conversation
    end
    cb.parse_frontmatter = function()
      return frontmatter
    end
    cb.update_frontmatter = function(_, key, value)
      frontmatter[key] = value
      return true
    end
    cb.update_frontmatter_fields = function(_, updates)
      for key, value in pairs(updates) do
        frontmatter[key] = value
      end
      return true
    end
    return cb
  end

  local function state_of(cb)
    local value = cb.frontmatter.handoff_state
    if type(value) ~= "table" then
      return nil
    end
    local parts = {}
    local function collect(v)
      if type(v) == "string" then
        parts[#parts + 1] = v
      elseif type(v) == "table" then
        for _, item in pairs(v) do
          collect(item)
        end
      end
    end
    collect(value)
    if #parts == 0 then
      return nil
    end
    return table.concat(parts, "\n")
  end

  local function sync_adapter(response)
    local adapter = { calls = {} }
    adapter.stream = function(_, prompt, opts, _on_chunk, on_done)
      adapter.calls[#adapter.calls + 1] = { prompt = prompt, opts = opts }
      on_done(type(response) == "function" and response(prompt) or response)
    end
    return adapter
  end

  local function async_adapter()
    local adapter = { calls = {}, pending = {} }
    adapter.stream = function(_, prompt, _opts, _on_chunk, on_done)
      adapter.calls[#adapter.calls + 1] = prompt
      adapter.pending[#adapter.pending + 1] = on_done
    end
    adapter.complete = function(response)
      local on_done = table.remove(adapter.pending, 1)
      assert.is_truthy(on_done)
      on_done(response)
    end
    return adapter
  end

  -- 生成モデルが返す形の完全な応答（束1件）。本文は実施節の項目に置く
  local function state(body)
    local item = body:match("^%-%s+(.*)$") or body
    return "## handoff-state\n\n"
      .. "### 目的: テストの目的\n\n"
      .. "#### 実施・検証済み事項\n\n- "
      .. item
      .. "\n\n#### 未完了・不確実性と次の作業\n\n- なし"
  end

  before_each(function()
    original_prompt_loader = package.loaded["vibing.core.utils.prompt_loader"]
    package.loaded["vibing.core.utils.prompt_loader"] = {
      load = function(_, replacements)
        return "PREVIOUS:\n"
          .. (replacements.previous_state or "")
          .. "\nNEW:\n"
          .. (replacements.new_exchange or "")
      end,
    }
  end)

  after_each(function()
    package.loaded["vibing.core.utils.prompt_loader"] = original_prompt_loader
    for _, buf in ipairs(buffers) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
    buffers = {}
  end)

  describe("_exchanges / _reflected_upto", function()
    it("drops exchanges without an assistant reply (failed or cancelled turns)", function()
      local conversation = {
        { role = "user", content = "失敗した依頼" },
        { role = "user", content = "成功した依頼" },
        { role = "assistant", content = "成功した回答" },
        { role = "user", content = "未送信の依頼" },
      }
      local exchanges = HandoffState._exchanges(conversation)
      assert.equals(1, #exchanges)
      assert.equals("成功した依頼", exchanges[1][1].content)
    end)

    it("only credits exchanges whose fingerprint still matches the marker", function()
      local exchanges = HandoffState._exchanges(join_conversation(
        exchange("一通目", "一通目への回答"),
        exchange("二通目", "二通目への回答")
      ))

      assert.equals(0, HandoffState._reflected_upto({}, exchanges))
      assert.equals(
        2,
        HandoffState._reflected_upto({
          handoff_state = { count = 2, hash = HandoffState._prefix_fingerprint(exchanges, 2) },
        }, exchanges)
      )
      assert.equals(
        0,
        HandoffState._reflected_upto({
          handoff_state = { count = 2, hash = "stale-hash" },
        }, exchanges)
      )
      assert.equals(
        0,
        HandoffState._reflected_upto({
          handoff_state = { count = 9, hash = HandoffState._prefix_fingerprint(exchanges, 2) },
        }, exchanges)
      )
      -- 新形式の兄弟キーでも同じマーカーとして読む
      assert.equals(
        2,
        HandoffState._reflected_upto({
          handoff_state = { { purpose = "対象" } },
          handoff_state_count = 2,
          handoff_state_hash = HandoffState._prefix_fingerprint(exchanges, 2),
        }, exchanges)
      )
    end)

    it("invalidates the marker when an earlier reflected exchange was edited", function()
      local exchanges = HandoffState._exchanges(join_conversation(
        exchange("一通目", "一通目への回答"),
        exchange("二通目", "二通目への回答")
      ))
      local marker = {
        handoff_state = { count = 2, hash = HandoffState._prefix_fingerprint(exchanges, 2) },
      }
      assert.equals(2, HandoffState._reflected_upto(marker, exchanges))

      -- 末尾の交換はそのまま。先頭だけ手で書き換えても反映済みとは認めない
      local edited = HandoffState._exchanges(join_conversation(
        exchange("一通目（書き換え）", "一通目への回答"),
        exchange("二通目", "二通目への回答")
      ))
      assert.equals(0, HandoffState._reflected_upto(marker, edited))
    end)
  end)

  describe("after_turn_completed", function()
    it("does nothing while disabled (no model call is spent)", function()
      local adapter = sync_adapter({ content = state("- 状態") })
      local cb = chat_buffer({ conversation = exchange("依頼", "回答") })

      local handled = HandoffState.after_turn_completed(cb, { config = disabled_config, adapter = adapter })

      assert.is_false(handled)
      assert.equals(0, #adapter.calls)
      assert.is_nil(state_of(cb))
    end)

    it("writes the first state and advances the marker on success", function()
      local adapter = sync_adapter({ content = state("- テストを直す") })
      local conversation = exchange("最初の依頼です", "最初の回答です")
      local cb = chat_buffer({ conversation = conversation })

      assert.is_true(HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter }))

      assert.equals(1, #adapter.calls)
      assert.is_true(adapter.calls[1].opts.lightweight)
      assert.is_truthy(adapter.calls[1].prompt:find("最初の依頼です", 1, true))
      assert.is_truthy(adapter.calls[1].prompt:find("なし — 初回", 1, true))

      local written = state_of(cb)
      assert.is_truthy(written)
      assert.is_truthy(written:find("テストを直す", 1, true))
      assert.equals(1, cb.frontmatter.handoff_state_count)
      assert.equals(HandoffState._prefix_fingerprint(HandoffState._exchanges(conversation), 1), cb.frontmatter.handoff_state_hash)
    end)

    it("keeps fenced user content instead of cleaning it away like the summary path", function()
      local adapter = sync_adapter({ content = state("- 状態") })
      local cb = chat_buffer({
        conversation = exchange(
          "条件です。\n```\nPolicy: NEVER_PUSH\n```\n進めてください。",
          "了解しました。"
        ),
      })

      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      assert.equals(1, #adapter.calls)
      assert.is_truthy(adapter.calls[1].prompt:find("NEVER_PUSH", 1, true))
    end)

    it("rebuilds from all exchanges when the state fields were deleted but the marker remains", function()
      local conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です"),
        exchange("三番目の依頼です", "三番目の回答です")
      )
      local exchanges = HandoffState._exchanges(conversation)
      local cb = chat_buffer({
        conversation = conversation,
        frontmatter = {
          handoff_state_count = 2,
          handoff_state_hash = HandoffState._prefix_fingerprint(exchanges, 2),
        },
      })
      local adapter = sync_adapter({ content = state("- 作り直した状態") })

      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      -- マーカーだけを信じると最初の2件が飛ぶ。本文フィールドが無いので全件渡る
      assert.equals(1, #adapter.calls)
      assert.is_truthy(adapter.calls[1].prompt:find("最初の依頼です", 1, true))
      assert.equals(3, cb.frontmatter.handoff_state_count)
    end)

    it("folds an over-budget backlog oldest-first without marking unsent exchanges reflected", function()
      local conversation = {}
      for i = 1, 30 do
        conversation[#conversation + 1] = { role = "user", content = "依頼" .. i .. "です" }
        conversation[#conversation + 1] = { role = "assistant", content = string.rep("あ", 3100) }
      end
      local cb = chat_buffer({ conversation = conversation })
      local adapter = sync_adapter({ content = state("- 状態") })

      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      local first_marker = cb.frontmatter.handoff_state_count
      assert.is_true(first_marker > 0 and first_marker < 30, "first batch marker: " .. tostring(first_marker))
      assert.is_nil(adapter.calls[1].prompt:find("依頼30です", 1, true))

      for _ = 1, 10 do
        if cb.frontmatter.handoff_state_count == 30 then
          break
        end
        HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })
      end

      assert.equals(30, cb.frontmatter.handoff_state_count)
      assert.is_truthy(adapter.calls[2].prompt:find("依頼30です", 1, true))
    end)

    it("sends only the previous state plus the new exchange on the next turn", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      local first = sync_adapter({ content = state("- 一回目の状態") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = first })
      assert.equals(1, #first.calls)

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("三番目の依頼です", "三番目の回答です")
      )
      local second = sync_adapter({ content = state("- 二回目の状態") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = second })

      assert.equals(1, #second.calls)
      assert.is_truthy(second.calls[1].prompt:find("一回目の状態", 1, true))
      assert.is_truthy(second.calls[1].prompt:find("三番目の依頼です", 1, true))
      assert.is_nil(second.calls[1].prompt:find("最初の依頼です", 1, true))
      assert.equals(2, cb.frontmatter.handoff_state_count)
    end)

    it("does not call the model again when nothing is unreflected", function()
      local cb = chat_buffer({ conversation = exchange("依頼", "回答") })
      local adapter = sync_adapter({ content = state("- 状態") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })
      local handled = HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })
      assert.is_false(handled)
      assert.equals(1, #adapter.calls)
    end)

    it("keeps the previous state and marker when the update call fails", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 良い状態") }),
      })
      local before = state_of(cb)

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ error = "usage limit reached" }),
      })

      assert.equals(before, state_of(cb))
      assert.equals(1, cb.frontmatter.handoff_state_count)
    end)

    it("warns when the frontmatter writer reports failure by returning false instead of raising", function()
      local cb = chat_buffer({ conversation = exchange("依頼です", "回答です") })
      -- 実物の書き戻しは frontmatter が消えた場合に例外でなく false を返す。
      -- 状態とマーカーは1回の書き込みになったため、失敗時はどちらも残らない
      cb.update_frontmatter_fields = function()
        return false
      end

      local notified = {}
      local original_notify = vim.notify
      vim.notify = function(message)
        notified[#notified + 1] = message
      end
      local ok_call, call_err = pcall(
        HandoffState.after_turn_completed,
        cb,
        { config = enabled_config, adapter = sync_adapter({ content = state("- 状態") }) }
      )
      vim.notify = original_notify

      assert.is_true(ok_call, tostring(call_err))
      assert.is_truthy(
        table.concat(notified, "\n"):find("could not write the handoff-state; keeping the previous state", 1, true)
      )
      assert.is_nil(state_of(cb))
    end)

    it("refolds a failed update's exchanges on the next successful turn instead of dropping them", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 良い状態") }),
      })

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ error = "usage limit reached" }),
      })
      assert.equals(1, cb.frontmatter.handoff_state_count)

      -- 失敗した更新の交換は捨てられていない。次に成功したターンで両方まとめて畳み直す
      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です"),
        exchange("三番目の依頼です", "三番目の回答です")
      )
      local recovered = sync_adapter({ content = state("- 回復した状態") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = recovered })

      assert.equals(1, #recovered.calls)
      assert.is_truthy(recovered.calls[1].prompt:find("二番目の依頼です", 1, true))
      assert.is_truthy(recovered.calls[1].prompt:find("三番目の依頼です", 1, true))
      assert.equals(3, cb.frontmatter.handoff_state_count)
    end)

    it("keeps the previous state when the response lacks the required sections", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 良い状態") }),
      })
      local before = state_of(cb)

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = "## handoff-state\n\n- 処理しました" }),
      })

      assert.equals(before, state_of(cb))
      assert.equals(1, cb.frontmatter.handoff_state_count)
    end)

    it("sends every message of a single oversized exchange instead of dropping its middle", function()
      local conversation = { { role = "user", content = "依頼です" } }
      for i = 1, 60 do
        conversation[#conversation + 1] = { role = "assistant", content = "回答" .. i .. "です" }
      end
      local cb = chat_buffer({ conversation = conversation })
      local adapter = sync_adapter({ content = state("- 状態") })

      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      assert.equals(1, #adapter.calls)
      assert.is_truthy(adapter.calls[1].prompt:find("回答5です", 1, true))
      assert.is_truthy(adapter.calls[1].prompt:find("回答60です", 1, true))
      assert.equals(1, cb.frontmatter.handoff_state_count)
    end)

    it("keeps the failure marker of an earlier failed turn when folding it in", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 良い状態") }),
      })

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        {
          { role = "user", content = "二番目の依頼です" },
          { role = "assistant", content = "データベースを作成しました。\n\n**Error:** permission denied" },
        },
        exchange("三番目の依頼です", "三番目の回答です")
      )
      local adapter = sync_adapter({ content = state("- 状態") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      assert.is_truthy(adapter.calls[1].prompt:find("**Error:** permission denied", 1, true))
      assert.equals(3, cb.frontmatter.handoff_state_count)
    end)

    it("rejects a state that would push the frontmatter past the scan ceiling", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 小さい状態") }),
      })
      local before = state_of(cb)

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )

      local filler = {}
      for _ = 1, 2100 do
        filler[#filler + 1] = "- x"
      end
      local oversized = "## handoff-state\n\n### 目的: 対象\n\n#### 実施・検証済み事項\n\n"
        .. table.concat(filler, "\n")
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = oversized }),
      })

      assert.equals(before, state_of(cb))
      assert.equals(1, cb.frontmatter.handoff_state_count)
    end)

    it("does not rewrite the section when the model returns it unchanged, but advances the marker", function()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 同じ状態") }),
      })
      local lines_before = vim.api.nvim_buf_get_lines(cb.buf, 0, -1, false)

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      HandoffState.after_turn_completed(cb, {
        config = enabled_config,
        adapter = sync_adapter({ content = state("- 同じ状態") }),
      })

      assert.are.same(lines_before, vim.api.nvim_buf_get_lines(cb.buf, 0, -1, false))
      assert.equals(2, cb.frontmatter.handoff_state_count)
    end)

    it("discards the result when the user edited the section while the update was running", function()
      local adapter = async_adapter()
      local cb = chat_buffer({ conversation = exchange("依頼です", "回答です") })

      assert.is_true(HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter }))

      -- 生成中にユーザーが状態を手で書き換えた
      cb.frontmatter.handoff_state = { { purpose = "手編集の目的", done = { "手編集です" } } }

      adapter.complete({ content = state("- 自動生成です") })

      local kept = state_of(cb)
      assert.is_truthy(kept)
      assert.is_truthy(kept:find("手編集です", 1, true))
      assert.is_nil(kept:find("自動生成です", 1, true))
      assert.is_nil(cb.frontmatter.handoff_state_count)
    end)

    it("retries on the hand-edited state when a follow-up was queued during generation", function()
      local adapter = async_adapter()
      local cb = chat_buffer({ conversation = exchange("依頼です", "回答です") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      -- 生成中に手編集が入り、さらに別のターンの完了が溜まる
      cb.frontmatter.handoff_state = { { purpose = "手編集の目的", done = { "手編集です" } } }
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      adapter.complete({ content = state("- 自動生成です") })

      -- 破棄された生成をそのまま終わらせず、手編集を土台に2本目が始まる
      assert.is_true(vim.wait(1000, function()
        return #adapter.calls >= 2
      end, 10))
      assert.is_truthy(adapter.calls[2]:find("手編集です", 1, true))

      adapter.complete({ content = state("- 編集を土台にした状態") })
      local kept = state_of(cb)
      assert.is_truthy(kept:find("編集を土台にした状態", 1, true))
      assert.is_nil(kept:find("自動生成です", 1, true))
      assert.equals(1, cb.frontmatter.handoff_state_count)
    end)

    it("skips the update without a model call when the previous state is oversized", function()
      local body_lines = {}
      for _ = 1, 3000 do
        body_lines[#body_lines + 1] = "- " .. string.rep("あ", 40)
      end
      local cb = chat_buffer({
        conversation = exchange("依頼", "回答"),
        frontmatter = { handoff_state = { { purpose = "対象", done = body_lines } } },
      })
      local adapter = sync_adapter({ content = state("- 状態") })

      local handled = HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      assert.is_false(handled)
      assert.equals(0, #adapter.calls)
      assert.is_nil(cb.frontmatter.handoff_state_count)
    end)

    it("coalesces a turn that finishes during generation into one follow-up update", function()
      local adapter = async_adapter()
      local cb = chat_buffer({ conversation = exchange("最初の依頼です", "最初の回答です") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })
      assert.equals(1, #adapter.calls)

      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      assert.is_true(HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter }))
      cb.conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です"),
        exchange("三番目の依頼です", "三番目の回答です")
      )
      assert.is_true(HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter }))
      assert.equals(1, #adapter.calls)

      adapter.complete({ content = state("- 一回目の状態") })
      assert.is_true(vim.wait(1000, function()
        return #adapter.calls >= 2
      end, 10))
      assert.is_truthy(adapter.calls[2]:find("三番目の依頼です", 1, true))

      adapter.complete({ content = state("- 二回目の状態") })
      assert.equals(3, cb.frontmatter.handoff_state_count)
      assert.is_truthy(state_of(cb):find("二回目の状態", 1, true))
    end)

    it("defers the write while the next turn is already sending", function()
      local adapter = async_adapter()
      local cb = chat_buffer({ conversation = exchange("依頼です", "回答です") })
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })

      cb.sending = true
      adapter.complete({ content = state("- 生成された状態") })
      assert.is_nil(state_of(cb))
      assert.is_nil(cb.frontmatter.handoff_state_count)

      cb.sending = false
      HandoffState.after_turn_completed(cb, { config = enabled_config, adapter = adapter })
      assert.equals(2, #adapter.calls)
      adapter.complete({ content = state("- 生成された状態") })
      assert.is_truthy(state_of(cb):find("生成された状態", 1, true))
      assert.equals(1, cb.frontmatter.handoff_state_count)
    end)
  end)

  describe("resume_payload", function()
    local function payload_buffer()
      local conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      local exchanges = HandoffState._exchanges(conversation)
      return chat_buffer({
        conversation = conversation,
        frontmatter = {
          handoff_state = {
            { purpose = "状態の要点です", constraints = { "commit/push/PRはしない" } },
          },
          handoff_state_count = 1,
          handoff_state_hash = HandoffState._prefix_fingerprint(exchanges, 1),
        },
      })
    end

    it("embeds the state plus only the unreflected exchanges", function()
      local payload = HandoffState.resume_payload(payload_buffer())
      assert.is_truthy(payload)
      assert.is_truthy(payload:find("状態の要点です", 1, true))
      -- 再開後も制約が残ることが要件そのものなので、制約行が payload に含まれることを固定する
      assert.is_truthy(payload:find("commit/push/PRはしない", 1, true))
      assert.is_truthy(payload:find("二番目の依頼です", 1, true))
      assert.is_nil(payload:find("最初の依頼です", 1, true))
      assert.is_truthy(payload:find("do not fetch the full buffer", 1, true))
    end)

    it("still resumes from the legacy flat map with its nested marker", function()
      local conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      local exchanges = HandoffState._exchanges(conversation)
      local cb = chat_buffer({
        conversation = conversation,
        frontmatter = {
          handoff_state = {
            count = 1,
            hash = HandoffState._prefix_fingerprint(exchanges, 1),
            purpose = "- 状態の要点です",
            constraints = "- commit/push/PRはしない",
          },
        },
      })

      local payload = HandoffState.resume_payload(cb)

      assert.is_truthy(payload)
      assert.is_truthy(payload:find("状態の要点です", 1, true))
      assert.is_truthy(payload:find("commit/push/PRはしない", 1, true))
      assert.is_truthy(payload:find("二番目の依頼です", 1, true))
      assert.is_nil(payload:find("最初の依頼です", 1, true))
    end)

    it("says everything is already folded when no exchange is unreflected", function()
      local conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      local exchanges = HandoffState._exchanges(conversation)
      local cb = chat_buffer({
        conversation = conversation,
        frontmatter = {
          handoff_state = { { purpose = "状態の要点です" } },
          handoff_state_count = 2,
          handoff_state_hash = HandoffState._prefix_fingerprint(exchanges, 2),
        },
      })

      local payload = HandoffState.resume_payload(cb)

      assert.is_truthy(payload)
      assert.is_truthy(payload:find("状態の要点です", 1, true))
      assert.is_truthy(payload:find("already folded", 1, true))
      assert.is_nil(payload:find("最初の依頼です", 1, true))
      assert.is_nil(payload:find("二番目の依頼です", 1, true))
    end)

    it("returns nil without a handoff_state field (legacy full re-read takes over)", function()
      local cb = chat_buffer({ conversation = exchange("依頼", "回答") })
      assert.is_nil(HandoffState.resume_payload(cb))
    end)

    it("keeps a request that never received a reply in the payload", function()
      local conversation = join_conversation(
        exchange("最初の依頼です", "最初の回答です"),
        exchange("二番目の依頼です", "二番目の回答です")
      )
      -- 失敗・キャンセルで返答が描かれなかった依頼。完了交換ではないので状態には無い
      conversation[#conversation + 1] = { role = "user", content = "未回答の依頼です" }
      local exchanges = HandoffState._exchanges(conversation)
      local cb = chat_buffer({
        conversation = conversation,
        frontmatter = {
          handoff_state = { { purpose = "状態の要点です" } },
          handoff_state_count = 1,
          handoff_state_hash = HandoffState._prefix_fingerprint(exchanges, 1),
        },
      })

      local payload = HandoffState.resume_payload(cb)

      assert.is_truthy(payload)
      assert.is_truthy(payload:find("未回答の依頼です", 1, true))
      assert.is_truthy(payload:find("never received a completed reply", 1, true))
    end)

    it("counts the trailing instructions toward the payload size limit", function()
      local cb = payload_buffer()
      local payload = assert(HandoffState.resume_payload(cb))

      local original_max = HandoffState.MAX_RESUME_CHARS
      HandoffState.MAX_RESUME_CHARS = vim.fn.strchars(payload) - 100
      local limited = HandoffState.resume_payload(cb)
      HandoffState.MAX_RESUME_CHARS = original_max

      assert.is_nil(limited)
    end)

    it("returns nil when the payload would be too large", function()
      local body_lines = {}
      for _ = 1, 3000 do
        body_lines[#body_lines + 1] = "- " .. string.rep("あ", 40)
      end
      local cb = chat_buffer({
        conversation = exchange("依頼", "回答"),
        frontmatter = { handoff_state = { { purpose = "対象", done = body_lines } } },
      })
      assert.is_nil(HandoffState.resume_payload(cb))
    end)
  end)

  it("stores the marker through the existing frontmatter parser, ordered with its peers", function()
    local Frontmatter = require("vibing.infrastructure.storage.frontmatter")
    local content = Frontmatter.serialize({
      ["vibing.nvim"] = true,
      working_dir = ".",
      agent = "claude",
    }, "body")
    local updated = Frontmatter.update(content, {
      handoff_state = {
        {
          purpose = "対象",
          constraints = { "commit/push/PRはしない" },
          done = { "直す\n\n---\n\n## メモ\n- 続き" },
        },
      },
      handoff_state_count = 3,
      handoff_state_hash = "abc123",
    })

    local data = Frontmatter.parse(updated)
    assert.equals(3, data.handoff_state_count)
    assert.equals("abc123", data.handoff_state_hash)
    -- 束は配列として往復し、項目中の見出しや `---` の行でfrontmatterが閉じない
    assert.equals("対象", data.handoff_state[1].purpose)
    assert.same({ "commit/push/PRはしない" }, data.handoff_state[1].constraints)
    assert.same({ "直す\n\n---\n\n## メモ\n- 続き" }, data.handoff_state[1].done)
    assert.equals(".", data.working_dir)

    local lines = Frontmatter.serialize_lines(data)
    local state_line, count_line, hash_line, working_dir_line
    for i, line in ipairs(lines) do
      if line:match("^handoff_state:") then
        state_line = i
      elseif line:match("^handoff_state_count:") then
        count_line = i
      elseif line:match("^handoff_state_hash:") then
        hash_line = i
      elseif line:match("^working_dir:") then
        working_dir_line = i
      end
    end
    assert.is_truthy(state_line and count_line and hash_line and working_dir_line)
    assert.is_true(state_line < count_line and count_line < hash_line and hash_line < working_dir_line)
  end)
end)
