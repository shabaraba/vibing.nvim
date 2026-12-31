-- Gates the `chat_handoff_state` template against the parser that consumes its output,
-- the same contract `summary_prompt_spec` pins for `chat_summary`: the example block is fed
-- to the real `insert_or_update` twice, because a stray level-2 heading in the body only
-- bites on the update path, where the section search ends the section at that heading and
-- orphans the tail of the previous state.

local PromptLoader = require("vibing.core.utils.prompt_loader")
local HandoffInserter = require("vibing.presentation.chat.modules.handoff_inserter")
local HandoffState = require("vibing.application.chat.handoff_state")

describe("chat_handoff_state prompt", function()
  local template = assert(PromptLoader.load("chat_handoff_state"))
  local example = template:match("```markdown\n(.-)\n```")

  local function occurrences(lines, needle)
    local n = 0
    for _, line in ipairs(lines) do
      if line == needle then
        n = n + 1
      end
    end
    return n
  end

  it("demonstrates an example the handoff inserter keeps whole across a re-run", function()
    assert.is_truthy(example, "no ```markdown example block found in the template")

    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "# Vibing Chat", "", "---" })

    assert.is_true(HandoffInserter.insert_or_update(buf, example), "first insert was rejected")
    assert.is_true(HandoffInserter.insert_or_update(buf, example), "re-insert was rejected")

    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local example_lines = vim.split(example, "\n", { plain = true })
    local tail = example_lines[#example_lines]
    assert.equals(1, occurrences(lines, tail), "the example's tail was orphaned by the update path")

    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("keeps all six sections the format exists for, in order", function()
    assert.is_truthy(example, "no ```markdown example block found in the template")

    local headings = {
      "### 目的・完了条件",
      "### 決定と理由／却下案",
      "### 有効な制約と承認範囲",
      "### 実施・検証済み事項",
      "### 未完了・不確実性と次の作業",
      "### 根拠",
    }
    local at = 0
    for _, heading in ipairs(headings) do
      local found = example:find(heading, 1, true)
      assert.is_truthy(found, "example lost the section: " .. heading)
      assert.is_true(found > at, "section out of order: " .. heading)
      at = found
    end
  end)

  it("binds previous state and new exchange without leaving template variables behind", function()
    local prompt = assert(HandoffState._build_prompt("## handoff-state\n\n- 前回の状態", {
      { role = "user", content = "新しい依頼です" },
      { role = "assistant", content = "新しい回答です" },
    }))

    assert.is_nil(prompt:find("{{", 1, true))
    assert.is_truthy(prompt:find("前回の状態", 1, true))
    assert.is_truthy(prompt:find("新しい依頼です", 1, true))
    assert.is_truthy(prompt:find("新しい回答です", 1, true))
  end)
end)
