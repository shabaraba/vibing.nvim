-- Gates the `chat_handoff_state` template against the storage that consumes its output.
-- The example block is run through the real `_state_body` extraction and a YAML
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

    -- 保存形は束の配列。分割して書き戻しても全項目が一致する
    local bundles = assert(HandoffState._bundles_of(body), "example did not split into bundles")
    assert.equals(2, #bundles)
    assert.equals("全体に共通", bundles[1].purpose)
    assert.is_truthy(bundles[1].decisions and #bundles[1].decisions > 0, "example lost the global decisions")
    assert.is_truthy(bundles[1].constraints and #bundles[1].constraints > 0, "example lost the global constraints")
    assert.is_truthy(bundles[2].purpose:find("テストを直す", 1, true), "example lost the purpose bundle")
    local done_text = table.concat(bundles[2].done or {}, "\n")
    assert.is_truthy(done_text:find("根拠:", 1, true), "example must carry evidence on the claim line")

    local once = Yaml.decode(Yaml.encode({ handoff_state = bundles })).handoff_state
    local twice = Yaml.decode(Yaml.encode({ handoff_state = once })).handoff_state
    assert.same(bundles, once)
    assert.same(bundles, twice)

    local lines = vim.split(body, "\n", { plain = true })
    local example_lines = vim.split(example, "\n", { plain = true })
    assert.equals(example_lines[#example_lines], lines[#lines], "the example's tail was lost in storage")
  end)

  it("keeps the global bundle first and the field sections in order, with no evidence section", function()
    assert.is_truthy(example, "no ```markdown example block found in the template")

    assert.is_nil(example:find("### 根拠", 1, true), "evidence must ride on the claim line, not its own section")
    assert.is_nil(example:find("### 目的・完了条件", 1, true), "the legacy flat sections must not be demonstrated")

    local headings = {
      "### 全体",
      "#### 決定と理由／却下案",
      "#### 有効な制約と承認範囲",
      "### 目的:",
      "#### 実施・検証済み事項",
      "#### 未完了・不確実性と次の作業",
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
