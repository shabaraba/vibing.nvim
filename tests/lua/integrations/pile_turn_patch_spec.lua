local Patch = require("vibing.integrations.pile_turn_patch")

describe("pile turn patch", function()
  local root

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/.vibing/diffs", "p") -- mkdir-ok: rooted at tempname()
    for _, name in ipairs({ "b.lua", "a.lua" }) do
      vim.fn.writefile({ "x" }, root .. "/" .. name)
    end
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  local function write_patch(files)
    local lines = {}
    for _, f in ipairs(files) do
      table.insert(lines, ("diff --git a/%s b/%s"):format(f, f))
      table.insert(lines, "@@ -1 +1 @@")
    end
    local path = root .. "/.vibing/diffs/t.diff"
    vim.fn.writefile(lines, path)
    return path
  end

  it("lists existing files in patch order and counts deleted ones", function()
    local patch = write_patch({ "b.lua", "gone.lua", "a.lua" })
    local paths, skipped = Patch.paths_from_patch(patch, "/nowhere")
    assert.are.same({ root .. "/b.lua", root .. "/a.lua" }, paths)
    assert.equals(1, skipped)
  end)

  it("finds the last patch when the cursor is outside a turn", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      "## 2026-01-01 00:00:00 Assistant",
      "### Modified Files",
      "Diff: /tmp/old.diff",
      "## 2026-01-01 00:01:00 Assistant",
      "### Modified Files",
      "Diff: /tmp/new.diff",
      "## User",
      "",
    })
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_win_set_cursor(0, { 8, 0 })
    assert.equals("/tmp/new.diff", Patch.find_patch(buf))
  end)

  it("reads the new side of a rename", function()
    local lines = { "diff --git a/old.lua b/b.lua", "@@ -1 +1 @@" }
    local path = root .. "/.vibing/diffs/r.diff"
    vim.fn.writefile(lines, path)
    local paths = Patch.paths_from_patch(path, root)
    assert.are.same({ root .. "/b.lua" }, paths)
  end)

  it("reports falling back to the latest turn when the cursor turn has no patch", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      "## 2026-01-01 00:00:00 Assistant",
      "### Modified Files",
      "Diff: /tmp/only.diff",
      "## 2026-01-01 00:01:00 Assistant",
      "no edits here",
    })
    vim.api.nvim_set_current_buf(buf)
    vim.api.nvim_win_set_cursor(0, { 5, 0 })
    local patch, fell_back = Patch.find_patch(buf)
    assert.equals("/tmp/only.diff", patch)
    assert.is_true(fell_back)
    vim.api.nvim_win_set_cursor(0, { 3, 0 })
    local _, direct = Patch.find_patch(buf)
    assert.is_false(direct)
  end)

  it("counts a header it cannot parse as skipped instead of dropping it silently", function()
    local path = root .. "/.vibing/diffs/q.diff"
    vim.fn.writefile({ 'diff --git "a/\\346.lua" "b/\\346.lua"', "diff --git a/a.lua b/a.lua" }, path)
    local paths, skipped = Patch.paths_from_patch(path, root)
    assert.are.same({ root .. "/a.lua" }, paths)
    assert.equals(1, skipped)
  end)
end)
