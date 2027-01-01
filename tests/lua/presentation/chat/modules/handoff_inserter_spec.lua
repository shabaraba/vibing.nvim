-- `## handoff-state` セクションの挿入・抽出。`## summary` とは別セクションで、
-- 両者が同じヘッダ領域に共存できること（互いの境界を壊さないこと）を固定する。

describe("vibing.presentation.chat.modules.handoff_inserter", function()
  local Inserter = require("vibing.presentation.chat.modules.handoff_inserter")
  local SummaryInserter = require("vibing.presentation.chat.modules.summary_inserter")
  local bufs = {}

  local function make_buf(lines)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    bufs[#bufs + 1] = buf
    return buf
  end

  after_each(function()
    for _, buf in ipairs(bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
    bufs = {}
  end)

  local function plain_chat()
    return make_buf({
      "---",
      "vibing.nvim: true",
      "---",
      "# Vibing Chat",
      "---",
      "## User",
      "hello",
    })
  end

  it("inserts the section before the separator when none exists", function()
    local buf = plain_chat()

    assert.is_true(Inserter.insert_or_update(buf, "## handoff-state\n\n### 目的・完了条件\n- テスト"))

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local heading, separator
    for i, line in ipairs(lines) do
      if line == "## handoff-state" then
        heading = i
      end
      if line == "---" and heading and not separator then
        separator = i
      end
    end
    assert.is_truthy(heading)
    assert.is_truthy(separator)
    assert.is_true(heading < separator)
    assert.equals("- テスト", lines[heading + 3])
  end)

  it("coexists with a ## summary section without breaking either boundary", function()
    local buf = plain_chat()
    assert.is_true(SummaryInserter.insert_or_update(buf, "## summary\n\n### やったこと\n- 要約の内容"))

    assert.is_true(Inserter.insert_or_update(buf, "## handoff-state\n\n### 目的・完了条件\n- 状態の内容"))

    local summary = SummaryInserter.extract(buf)
    assert.is_truthy(summary)
    assert.is_nil(summary:find("状態の内容", 1, true))

    local state = Inserter.extract(buf)
    assert.is_truthy(state)
    assert.is_truthy(state:find("状態の内容", 1, true))
    assert.is_nil(state:find("要約の内容", 1, true))
  end)

  it("survives a later ## summary update written before it", function()
    -- summary はセクションを次の `## ` 見出しで終える前提なので、handoff-state が
    -- 先にあっても summary の挿入・更新がそれを巻き込まないことを固定する
    local buf = plain_chat()
    assert.is_true(Inserter.insert_or_update(buf, "## handoff-state\n\n- 状態の内容"))
    assert.is_true(SummaryInserter.insert_or_update(buf, "## summary\n\n- 要約v1"))
    assert.is_true(SummaryInserter.insert_or_update(buf, "## summary\n\n- 要約v2"))

    local state = Inserter.extract(buf)
    assert.is_truthy(state)
    assert.is_truthy(state:find("状態の内容", 1, true))

    local summary = SummaryInserter.extract(buf)
    assert.is_truthy(summary)
    assert.is_truthy(summary:find("要約v2", 1, true))
    assert.is_nil(summary:find("状態の内容", 1, true))
  end)

  it("rejects generated content that would break the section boundary", function()
    -- 見出しだけ／内側のレベル2見出し／単独の `---` 行は、抽出で尾が落ちたり本文が
    -- 消えたように見えたりする。書けてもマーカーだけ進むのが一番悪いので丸ごと拒否する
    for _, content in ipairs({
      "## handoff-state",
      "## handoff-state\n\n- 本文です\n\n## 別の見出し\n- 続きです",
      "## handoff-state\n\n- 本文です\n\n---\n- 続きです",
    }) do
      local buf = plain_chat()
      assert.is_false(Inserter.insert_or_update(buf, content))
      assert.is_nil(Inserter.extract(buf))
    end
  end)

  it("replaces only its own section on update", function()
    local buf = plain_chat()
    assert.is_true(Inserter.insert_or_update(buf, "## handoff-state\n\n- 古い状態"))
    assert.is_true(Inserter.insert_or_update(buf, "## handoff-state\n\n- 新しい状態"))

    local lines = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    assert.is_nil(lines:find("古い状態", 1, true))
    assert.is_truthy(lines:find("新しい状態", 1, true))
    assert.is_truthy(lines:find("hello", 1, true))
  end)

  it("rejects content that does not start with the heading", function()
    local buf = plain_chat()
    assert.is_false(Inserter.insert_or_update(buf, "ただの本文"))
    assert.is_nil(Inserter.extract(buf))
  end)

  it("extracts nothing when the section is absent or has no body", function()
    local buf = plain_chat()
    assert.is_nil(Inserter.extract(buf))

    local heading_only = make_buf({
      "---",
      "vibing.nvim: true",
      "---",
      "# Vibing Chat",
      "",
      "## handoff-state",
      "",
      "---",
      "## User",
      "hello",
    })
    assert.is_nil(Inserter.extract(heading_only))
  end)

  it("does not mistake frontmatter contents for the section", function()
    local buf = make_buf({
      "---",
      "vibing.nvim: true",
      "## handoff-state: not a section",
      "---",
      "# Vibing Chat",
      "---",
      "## User",
      "hello",
    })
    assert.is_nil(Inserter.extract(buf))
    assert.is_true(Inserter.insert_or_update(buf, "## handoff-state\n\n- 状態"))
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    assert.equals("## handoff-state: not a section", lines[3])
  end)
end)
