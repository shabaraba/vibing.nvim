describe("rpc handler pile", function()
  local pile_handler = require("vibing.infrastructure.rpc.handlers.pile")
  local window = require("vibing.infrastructure.rpc.handlers.window")

  local saved
  local file_a, file_b

  local function install_fake(overrides)
    local calls = {}
    local fake = {
      get_groups = function()
        return {
          {
            tab = 1,
            tabnr = 1,
            label = "Tab 1",
            buffers = {
              { buf = 5, path = "/x/a.lua", display_name = "a", alias = "A", modified = true, git_status = "M" },
            },
          },
          { label = "Unassigned", buffers = {} },
        }
      end,
      find_group = function(name)
        calls[#calls + 1] = { "find_group", name }
        return nil
      end,
      create_group = function(opts)
        calls[#calls + 1] = { "create_group", opts }
        return 7
      end,
      add_to_group = function(tab, paths)
        calls[#calls + 1] = { "add_to_group", tab, paths }
        return true
      end,
      remove_from_group = function(tab, bufs)
        calls[#calls + 1] = { "remove_from_group", tab, bufs }
        return true
      end,
      set_group_order = function(tab, bufs)
        calls[#calls + 1] = { "set_group_order", tab, bufs }
        return true
      end,
      get_window_color = function()
        return "#E06C75"
      end,
    }
    package.loaded["pile"] = vim.tbl_extend("force", fake, overrides or {})
    return calls
  end

  before_each(function()
    saved = package.loaded["pile"]
    file_a = vim.fn.tempname() .. "_a.lua"
    file_b = vim.fn.tempname() .. "_b.lua"
    vim.fn.writefile({ "return 1" }, file_a)
    vim.fn.writefile({ "return 2" }, file_b)
  end)

  after_each(function()
    package.loaded["pile"] = saved
    package.preload["pile"] = nil
    vim.fn.delete(file_a)
    vim.fn.delete(file_b)
  end)

  local function without_pile()
    package.loaded["pile"] = nil
    package.preload["pile"] = function()
      error("module 'pile' not found")
    end
  end

  describe("pile_groups", function()
    it("returns the groups in pile's order with the unassigned group last", function()
      install_fake()
      local result = pile_handler.pile_groups({})
      assert.equals(2, #result.groups)
      assert.equals("Tab 1", result.groups[1].label)
      assert.equals(1, result.groups[1].tabnr)
      assert.equals(5, result.groups[1].buffers[1].bufnr)
      assert.equals("A", result.groups[1].buffers[1].alias)
      assert.is_nil(result.groups[2].tabnr)
    end)

    it("explains that pile.nvim is missing", function()
      without_pile()
      local ok, err = pcall(pile_handler.pile_groups, {})
      assert.is_false(ok)
      assert.matches("pile.nvim is not installed", err)
    end)

    it("names the missing function when pile is too old", function()
      install_fake({ get_groups = false })
      local ok, err = pcall(pile_handler.pile_groups, {})
      assert.is_false(ok)
      assert.matches("too old: pile.get_groups%(%)", err)
    end)
  end)

  describe("pile_set_group", function()
    it("creates a missing group without taking focus", function()
      local calls = install_fake()
      local result = pile_handler.pile_set_group({ name = "tour", paths = { file_a, file_b } })
      assert.is_true(result.created)
      assert.equals(2, result.count)
      local create = calls[2]
      assert.equals("create_group", create[1])
      assert.equals("tour", create[2].name)
      assert.is_false(create[2].focus)
      assert.equals(2, #create[2].paths)
    end)

    it("focuses only when asked", function()
      local calls = install_fake()
      pile_handler.pile_set_group({ name = "tour", paths = { file_a }, focus = true })
      assert.is_true(calls[2][2].focus)
    end)

    it("updates an existing group: adds, drops the stale buffers, then orders", function()
      local calls = install_fake({
        find_group = function()
          return 1
        end,
      })
      local result = pile_handler.pile_set_group({ name = "tour", paths = { file_a } })
      assert.is_false(result.created)
      local order = vim.tbl_map(function(call)
        return call[1]
      end, calls)
      assert.same({ "add_to_group", "remove_from_group", "set_group_order" }, order)
      assert.same({ 5 }, calls[2][3])
    end)

    it("drops duplicate paths and counts the distinct files", function()
      local calls = install_fake()
      local result = pile_handler.pile_set_group({ name = "tour", paths = { file_a, file_b, file_a } })
      assert.equals(2, result.count)
      assert.equals(2, #calls[2][2].paths)
    end)

    it("raises when pile refuses an update", function()
      install_fake({
        find_group = function()
          return 1
        end,
        set_group_order = function()
          return false, "no such tab"
        end,
      })
      local ok, err = pcall(pile_handler.pile_set_group, { name = "tour", paths = { file_a } })
      assert.is_false(ok)
      assert.matches("no such tab", err)
    end)

    it("rejects a missing file before touching pile", function()
      local calls = install_fake()
      local ok, err = pcall(pile_handler.pile_set_group, { name = "tour", paths = { "/no/such/file.lua" } })
      assert.is_false(ok)
      assert.matches("does not exist", err)
      assert.equals(0, #calls)
    end)

    it("rejects an empty name", function()
      install_fake()
      local ok = pcall(pile_handler.pile_set_group, { name = "", paths = { file_a } })
      assert.is_false(ok)
    end)

    it("explains that pile.nvim is missing", function()
      without_pile()
      local ok, err = pcall(pile_handler.pile_set_group, { name = "tour", paths = { file_a } })
      assert.is_false(ok)
      assert.matches("pile.nvim is not installed", err)
    end)
  end)

  describe("list_windows", function()
    it("adds pile_color when pile knows the window", function()
      install_fake()
      assert.equals("#E06C75", window.list_windows({})[1].pile_color)
    end)

    it("leaves the entries without the field when pile is absent", function()
      without_pile()
      assert.is_nil(window.list_windows({})[1].pile_color)
    end)

    it("leaves the field out when pile has no colour or raises", function()
      install_fake({
        get_window_color = function()
          error("boom")
        end,
      })
      assert.is_nil(window.list_windows({})[1].pile_color)
    end)
  end)
end)
