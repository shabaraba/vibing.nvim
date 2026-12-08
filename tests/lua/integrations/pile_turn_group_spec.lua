local Group = require("vibing.integrations.pile_turn_group")

describe("pile turn group", function()
  local root
  local original_pile

  before_each(function()
    Group._reset_owners()
    require("vibing.config").setup({})
    original_pile = package.loaded["pile"]
    root = vim.fn.tempname()
    vim.fn.mkdir(root .. "/.vibing/diffs", "p") -- mkdir-ok: rooted at tempname()
    for _, name in ipairs({ "b.lua", "a.lua" }) do
      vim.fn.writefile({ "x" }, root .. "/" .. name)
    end
  end)

  after_each(function()
    package.loaded["pile"] = original_pile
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

  it("names the group after the chat file", function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, root .. "/chat-1.md")
    assert.equals("vibing: chat-1", Group.group_name(buf))
  end)

  local function stub_chat()
    local view = require("vibing.presentation.chat.view")
    local original_get = view.get_chat_buffer
    view.get_chat_buffer = function()
      return { get_cwd = function() return root end }
    end
    return function()
      view.get_chat_buffer = original_get
    end
  end

  local function chat_with_patch(patch)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, root .. "/chat-1.md")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "### Modified Files", "Diff: " .. patch })
    vim.api.nvim_set_current_buf(buf)
    return buf
  end

  it("creates the group once and replaces its contents on the second run", function()
    local restore = stub_chat()
    local patch = write_patch({ "b.lua", "a.lua" })
    local buf = chat_with_patch(patch)
    local calls = { created = 0, added = 0, removed = {}, order = nil }
    local tab = 7
    local exists = false
    package.loaded["pile"] = {
      find_group = function() return exists and tab or nil end,
      create_group = function(opts)
        calls.created = calls.created + 1
        exists = true
        assert.are.same({ root .. "/b.lua", root .. "/a.lua" }, opts.paths)
        assert.is_false(opts.focus)
        return tab
      end,
      add_to_group = function() calls.added = calls.added + 1 return true end,
      remove_from_group = function(_, bufs) calls.removed = bufs return true end,
      set_group_order = function(_, bufs) calls.order = bufs return true end,
      get_groups = function()
        return { { tab = tab, buffers = { { buf = 9999 }, { buf = vim.fn.bufadd(root .. "/a.lua") } } } }
      end,
    }
    local original_notify = vim.notify
    vim.notify = function() end
    local ok = pcall(function()
      Group.open(buf)
      Group.open(buf)
    end)
    vim.notify = original_notify
    restore()
    assert.is_true(ok)
    assert.equals(1, calls.created)
    assert.equals(1, calls.added)
    assert.are.same({ 9999 }, calls.removed)
    assert.are.same({ vim.fn.bufadd(root .. "/b.lua"), vim.fn.bufadd(root .. "/a.lua") }, calls.order)
  end)

  it("gives a second chat with the same stem its own group name", function()
    local function named(path)
      local buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_buf_set_name(buf, path)
      return buf
    end
    local first = named(root .. "/a/chat.md")
    local second = named(root .. "/b/chat.md")
    local third = named(root .. "/x/b/chat.md")
    local n1 = Group.group_name(first)
    assert.equals("vibing: chat", n1)
    assert.equals(n1, Group.group_name(first))
    local n2 = Group.group_name(second)
    assert.equals("vibing: chat [b]", n2)
    local n3 = Group.group_name(third)
    assert.are_not.equal(n2, n3)
    assert.matches("^vibing: chat %[%x+%]$", n3)
  end)

  it("does nothing and says why when integrations.pile.enabled is false", function()
    local messages = {}
    local original_notify = vim.notify
    vim.notify = function(msg)
      table.insert(messages, msg)
    end
    local restore = stub_chat()
    local created = false
    package.loaded["pile"] = {
      create_group = function() created = true end,
      find_group = function() end,
      add_to_group = function() end,
      remove_from_group = function() end,
      set_group_order = function() end,
      get_groups = function() return {} end,
    }
    require("vibing.config").setup({ integrations = { pile = { enabled = false } } })
    local buf = chat_with_patch(write_patch({ "a.lua" }))
    local ok = pcall(Group.open, buf)
    restore()
    vim.notify = original_notify
    assert.is_true(ok)
    assert.is_false(created)
    assert.matches("integrations.pile.enabled is false", messages[1])
  end)

  it("says in the notification that the latest turn was used", function()
    local messages = {}
    local original_notify = vim.notify
    vim.notify = function(msg)
      table.insert(messages, msg)
    end
    local restore = stub_chat()
    package.loaded["pile"] = {
      find_group = function() end,
      create_group = function() return 1 end,
      add_to_group = function() return true end,
      remove_from_group = function() return true end,
      set_group_order = function() return true end,
      get_groups = function() return {} end,
    }
    local buf = chat_with_patch(write_patch({ "a.lua" }))
    vim.api.nvim_buf_set_lines(buf, -1, -1, false, { "## 2026-01-01 00:01:00 Assistant", "no edits" })
    vim.api.nvim_win_set_cursor(0, { 4, 0 })
    pcall(Group.open, buf)
    restore()
    vim.notify = original_notify
    assert.matches("latest turn was used", messages[1])
  end)

  it("notifies instead of erroring when pile is missing or old", function()
    local messages = {}
    local original_notify = vim.notify
    vim.notify = function(msg)
      table.insert(messages, msg)
    end
    local restore = stub_chat()
    package.loaded["pile"] = { create_group = function() end }
    local ok = pcall(Group.open, vim.api.nvim_get_current_buf())
    restore()
    vim.notify = original_notify
    assert.is_true(ok)
    assert.matches("too old", messages[1])
  end)
end)
