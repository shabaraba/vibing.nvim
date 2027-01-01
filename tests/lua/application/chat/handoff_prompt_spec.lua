-- Gates the `chat_handoff_state` template against the storage that consumes its output.
-- The example block is run through the real `_state_body` extraction and a YAML block-scalar
-- round trip twice: the first pins that the example is accepted and its heading stripped, the
-- second that what was stored survives being read back and written again unchanged (frontmatter
-- is re-encoded on every field update, so a lossy round trip would erode the state turn by turn).

local PromptLoader = require("vibing.core.utils.prompt_loader")
local HandoffState = require("vibing.application.chat.handoff_state")
local Yaml = require("vibing.core.utils.yaml")

describe("chat_handoff_state prompt", function()
  local template = assert(PromptLoader.load("chat_handoff_state"))
  local example = template:match("```markdown\n(.-)\n```")

  it("demonstrates an example the storage keeps whole across a re-encode", function()
    assert.is_truthy(example, "no ```markdown example block found in the template")

    local body = assert(HandoffState._state_body(example), "example was rejected as malformed")
    assert.is_nil(body:match("^##%s"), "the stored body must not keep the level-2 heading")

    -- 保存形はネストマップ。分割して書き戻しても全項目が一致する
    local fields = HandoffState._fields_of(body)
    for _, key in ipairs({ "purpose", "decisions", "constraints", "done", "remaining", "evidence" }) do
      assert.is_truthy(fields[key] and fields[key] ~= "", "example lost the field: " .. key)
    end

    local once = Yaml.decode(Yaml.encode({ handoff_state = fields })).handoff_state
    local twice = Yaml.decode(Yaml.encode({ handoff_state = once })).handoff_state
    assert.same(fields, once)
    assert.same(fields, twice)

    local lines = vim.split(body, "\n", { plain = true })
    local example_lines = vim.split(example, "\n", { plain = true })
    assert.equals(example_lines[#example_lines], lines[#lines], "the example's tail was lost in storage")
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
    local prompt = assert(HandoffState._build_prompt("### 目的・完了条件\n\n- 前回の状態", {
      { role = "user", content = "新しい依頼です" },
      { role = "assistant", content = "新しい回答です" },
    }))

    assert.is_nil(prompt:find("{{", 1, true))
    assert.is_truthy(prompt:find("前回の状態", 1, true))
    assert.is_truthy(prompt:find("新しい依頼です", 1, true))
    assert.is_truthy(prompt:find("新しい回答です", 1, true))
  end)
end)
