local Config = require("vibing.config")
local Fs = require("vibing.core.utils.fs")

describe("pile worktree groups", function()
  local Groups
  local api
  local root
  local worktree
  local original = {}

  local function git(cwd, ...)
    local result = vim.system({ "git", ... }, { cwd = cwd, text = true }):wait()
    assert.equals(0, result.code, result.stderr)
  end

  local function fake_api()
    local fake = { groups = {}, created = {}, added = {} }
    fake.find_group = function(name)
      return fake.groups[name]
    end
    fake.create_group = function(opts)
      if opts.paths and opts.bufs then
        return nil, "give either paths or bufs, not both"
      end
      table.insert(fake.created, opts)
      fake.groups[opts.name] = #fake.created
      return fake.groups[opts.name]
    end
    fake.add_to_group = function(tab, items)
      table.insert(fake.added, { tab = tab, items = items })
      return true
    end
    return fake
  end

  local function use_chat(cwd)
    package.loaded["vibing.presentation.chat.view"] = {
      get_chat_buffer = function()
        return {
          get_cwd = function()
            return cwd
          end,
        }
      end,
    }
  end

  before_each(function()
    original.pile = package.loaded["pile"]
    original.preload = package.preload["pile"]
    original.view = package.loaded["vibing.presentation.chat.view"]
    original.cwd = vim.fn.getcwd()

    local tmp = vim.fn.tempname()
    Fs.ensure_dir(tmp)
    root = vim.fn.resolve(tmp)
    git(root, "init", "-q", "-b", "main")
    git(root, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "init")
    worktree = root .. "/.vibing/worktrees/feat/x"
    git(root, "worktree", "add", "-q", "-b", "feat/x", worktree)
    vim.cmd.cd(root)

    Config.setup({})
    api = fake_api()
    package.loaded["pile"] = api
    package.loaded["vibing.integrations.pile_worktree_groups"] = nil
    Groups = require("vibing.integrations.pile_worktree_groups")
  end)

  after_each(function()
    vim.cmd.cd(original.cwd)
    package.loaded["pile"] = original.pile
    package.preload["pile"] = original.preload
    package.loaded["vibing.presentation.chat.view"] = original.view
    package.loaded["vibing.integrations.pile_worktree_groups"] = nil
    vim.fn.delete(root, "rf")
    Config.setup({})
  end)

  it("names the group after the branch directory, slashes included", function()
    local name, worktree_root = Groups.group_name(worktree)
    assert.equals("feat/x", name)
    assert.equals(worktree, worktree_root)
    assert.equals("feat/x", (Groups.group_name(worktree .. "/")))
  end)

  it("resolves a subdirectory of the worktree to the same group and root", function()
    Fs.ensure_dir(worktree .. "/lua/sub")
    local name, worktree_root = Groups.group_name(worktree .. "/lua/sub")
    assert.equals("feat/x", name)
    assert.equals(worktree, worktree_root)
  end)

  it("has no group for the main checkout", function()
    assert.is_nil(Groups.group_name(root))
  end)

  it("creates the group unfocused with the chat buffer, then reuses it for a second chat", function()
    use_chat(worktree)
    local first = vim.api.nvim_create_buf(true, false)
    local second = vim.api.nvim_create_buf(true, false)

    Groups.sync(first)
    Groups.sync(second)

    assert.equals(1, #api.created)
    assert.equals("feat/x", api.created[1].name)
    assert.is_false(api.created[1].focus)
    assert.same({ first }, api.created[1].bufs)
    assert.is_nil(api.created[1].paths)
    assert.same({ second }, api.added[1].items)
  end)

  it("creates the group unfocused with the changed files that exist inside the worktree", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    local inside = worktree .. "/a.lua"
    vim.fn.writefile({ "x" }, inside)

    Groups.add_files(chat, { inside })

    assert.equals(1, #api.created)
    assert.equals("feat/x", api.created[1].name)
    assert.is_false(api.created[1].focus)
    assert.same({ inside }, api.created[1].paths)
    assert.is_nil(api.created[1].bufs)
  end)

  it("adds changed files to the group that already exists", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    local inside = worktree .. "/a.lua"
    vim.fn.writefile({ "x" }, inside)
    Groups.sync(chat)

    Groups.add_files(chat, { inside })

    assert.equals(1, #api.created)
    assert.same({ inside }, api.added[1].items)
  end)

  it("leaves out a changed file outside the worktree", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    local outside = root .. "/b.lua"
    vim.fn.writefile({ "x" }, outside)

    Groups.add_files(chat, { outside })

    assert.equals(0, #api.created)
    assert.equals(0, #api.added)
  end)

  it("leaves out a changed file that no longer exists", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)

    Groups.add_files(chat, { worktree .. "/gone.lua" })

    assert.equals(0, #api.created)
    assert.equals(0, #api.added)
  end)

  it("does nothing for a chat outside a worktree", function()
    use_chat(root)
    Groups.sync(vim.api.nvim_create_buf(true, false))
    assert.equals(0, #api.created)
  end)

  it("does nothing when disabled", function()
    Config.setup({ integrations = { pile = { worktree_groups = false } } })
    use_chat(worktree)
    Groups.sync(vim.api.nvim_create_buf(true, false))
    assert.equals(0, #api.created)
  end)

  it("does nothing when pile is missing or too old", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    local touched = false
    package.loaded["pile"] = {
      find_group = function()
        touched = true
      end,
      create_group = function()
        touched = true
      end,
    }
    assert.has_no.errors(function()
      Groups.sync(chat)
    end)
    assert.is_false(touched)
    package.loaded["pile"] = nil
    package.preload["pile"] = function()
      error("pile.nvim is not installed")
    end
    assert.has_no.errors(function()
      Groups.sync(chat)
    end)
  end)

  it("does nothing when pile integration is disabled as a whole", function()
    Config.setup({ integrations = { pile = { enabled = false } } })
    use_chat(worktree)
    Groups.sync(vim.api.nvim_create_buf(true, false))
    assert.equals(0, #api.created)
  end)

  it("adds no files when either switch is off", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    local inside = worktree .. "/a.lua"
    vim.fn.writefile({ "x" }, inside)
    for _, integrations in ipairs({ { pile = { enabled = false } }, { pile = { worktree_groups = false } } }) do
      Config.setup({ integrations = integrations })
      Groups.add_files(chat, { inside })
    end
    assert.equals(0, #api.created)
    assert.equals(0, #api.added)
  end)

  it("keeps going when pile raises", function()
    use_chat(worktree)
    api.find_group = function()
      error("boom")
    end
    assert.has_no.errors(function()
      Groups.sync(vim.api.nvim_create_buf(true, false))
    end)
    assert.equals(0, #api.created)
  end)

  it("names the group from the worktree path even when Neovim is inside another worktree", function()
    vim.cmd.cd(worktree)
    assert.equals("feat/x", (Groups.group_name(worktree)))
  end)

  it("names a worktree made inside another worktree relative to its own repository", function()
    git(worktree, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "c")
    local nested = worktree .. "/.vibing/worktrees/inner"
    git(worktree, "worktree", "add", "-q", "-b", "inner", nested)
    local name, worktree_root = Groups.group_name(nested)
    assert.equals("inner", name)
    assert.equals(nested, worktree_root)
  end)

  it("adds only the files inside the worktree from a mixed list", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    local inside = worktree .. "/a.lua"
    local outside = root .. "/b.lua"
    vim.fn.writefile({ "x" }, inside)
    vim.fn.writefile({ "x" }, outside)

    Groups.add_files(chat, { outside, inside, worktree .. "/gone.lua" })

    assert.same({ inside }, api.created[1].paths)
  end)

  it("puts the chat in its group when a turn finishes", function()
    use_chat(worktree)
    local chat = vim.api.nvim_create_buf(true, false)
    Groups.setup()

    require("vibing.core.events").emit_response_done(chat)

    assert.equals(1, #api.created)
    assert.same({ chat }, api.created[1].bufs)
    pcall(vim.api.nvim_del_augroup_by_name, "VibingPileWorktreeGroups")
  end)

  describe("when pile refuses", function()
    local notified

    before_each(function()
      notified = {}
      original.notify = vim.notify
      vim.notify = function(message)
        table.insert(notified, message)
      end
    end)

    after_each(function()
      vim.notify = original.notify
    end)

    it("warns when create_group answers nil and an error", function()
      use_chat(worktree)
      api.create_group = function()
        return nil, "refused-create"
      end

      Groups.sync(vim.api.nvim_create_buf(true, false))

      assert.equals(1, #notified)
      assert.is_truthy(notified[1]:find("refused-create", 1, true))
    end)

    it("says so when pile refuses without a reason", function()
      use_chat(worktree)
      api.create_group = function()
        return nil
      end

      Groups.sync(vim.api.nvim_create_buf(true, false))

      assert.is_truthy(notified[1]:find("no reason given", 1, true))
    end)

    it("warns once for the same refusal", function()
      use_chat(worktree)
      api.create_group = function()
        return nil, "refused-twice"
      end

      Groups.sync(vim.api.nvim_create_buf(true, false))
      Groups.sync(vim.api.nvim_create_buf(true, false))

      assert.equals(1, #notified)
    end)

    it("warns when add_to_group answers false and an error", function()
      use_chat(worktree)
      Groups.sync(vim.api.nvim_create_buf(true, false))
      api.add_to_group = function()
        return false, "refused-add"
      end

      Groups.sync(vim.api.nvim_create_buf(true, false))

      assert.equals(1, #notified)
      assert.is_truthy(notified[1]:find("refused-add", 1, true))
    end)

    it("warns when pile raises", function()
      use_chat(worktree)
      api.find_group = function()
        error("raised-find")
      end

      Groups.sync(vim.api.nvim_create_buf(true, false))

      assert.equals(1, #notified)
      assert.is_truthy(notified[1]:find("raised-find", 1, true))
    end)

    it("warns when create_group raises", function()
      use_chat(worktree)
      api.create_group = function()
        error("raised-create")
      end

      Groups.sync(vim.api.nvim_create_buf(true, false))

      assert.equals(1, #notified)
      assert.is_truthy(notified[1]:find("raised-create", 1, true))
    end)

    it("stays silent when pile is missing or too old", function()
      use_chat(worktree)
      package.loaded["pile"] = { find_group = function() end }
      Groups.sync(vim.api.nvim_create_buf(true, false))
      assert.equals(0, #notified)
    end)
  end)
end)
