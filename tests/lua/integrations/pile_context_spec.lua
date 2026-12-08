local Config = require("vibing.config")

describe("pile context action", function()
  local original_api
  local original_preload
  local tmpdir
  local added
  local notices
  local original_manager
  local original_notify

  local function load()
    package.loaded["vibing.integrations.pile_context"] = nil
    return require("vibing.integrations.pile_context")
  end

  local function file_buffer(name)
    local path = tmpdir .. "/" .. name
    vim.fn.writefile({ "x" }, path)
    local bufnr = vim.fn.bufadd(path)
    return { buf = bufnr, path = path, display_name = name }
  end

  local function fake_api()
    local api = { actions = {} }
    api.register_action = function(name, def)
      api.actions[name] = def
      return true
    end
    api.unregister_action = function() end
    return api
  end

  before_each(function()
    original_api = package.loaded["pile"]
    original_preload = package.preload["pile"]
    original_manager = package.loaded["vibing.application.context.manager"]
    original_notify = package.loaded["vibing.core.utils.notify"]
    package.loaded["pile"] = nil
    package.preload["pile"] = function()
      error("pile.nvim is not installed")
    end
    tmpdir = vim.fn.tempname()
    vim.fn.mkdir(tmpdir, "p") -- mkdir-ok: rooted at tempname
    added = {}
    notices = {}
    package.loaded["vibing.application.context.manager"] = {
      add = function(paths)
        vim.list_extend(added, paths)
      end,
    }
    package.loaded["vibing.core.utils.notify"] = {
      warn = function(message)
        notices[#notices + 1] = message
      end,
    }
    Config.setup({})
  end)

  after_each(function()
    package.loaded["pile"] = original_api
    package.preload["pile"] = original_preload
    package.loaded["vibing.application.context.manager"] = original_manager
    package.loaded["vibing.core.utils.notify"] = original_notify
    package.loaded["vibing.integrations.pile_context"] = nil
    vim.fn.delete(tmpdir, "rf")
    Config.setup({})
  end)

  it("does nothing when pile is unavailable or too old", function()
    assert.has_no.errors(function()
      load().setup()
    end)
    package.loaded["pile"] = { register_action = function() end }
    local registered = false
    package.loaded["pile"].register_action = function()
      registered = true
    end
    load().setup()
    assert.is_false(registered)
  end)

  it("registers the action with the default keys in normal and visual mode", function()
    local api = fake_api()
    package.loaded["pile"] = api
    load().setup()
    local def = api.actions["vibing.add-context"]
    assert.equals("gC", def.keys)
    assert.same({ "n", "x" }, def.modes)
  end)

  it("uses configured keys and can be disabled", function()
    local api = fake_api()
    package.loaded["pile"] = api
    Config.setup({ integrations = { pile = { context = { keys = "ga" } } } })
    load().setup()
    assert.equals("ga", api.actions["vibing.add-context"].keys)

    local off = fake_api()
    package.loaded["pile"] = off
    Config.setup({ integrations = { pile = { context = { keys = false } } } })
    load().setup()
    assert.is_nil(off.actions["vibing.add-context"])
  end)

  it("unregisters the action when setup runs again with the keys disabled", function()
    local api = fake_api()
    local removed
    api.unregister_action = function(name)
      removed = name
    end
    package.loaded["pile"] = api
    local pile = load()
    pile.setup()
    Config.setup({ integrations = { pile = { context = { keys = false } } } })
    pile.setup()
    assert.equals("vibing.add-context", removed)
  end)

  it("adds file buffers once and reports the ones it skipped", function()
    local a = file_buffer("a.lua")
    local scratch = vim.api.nvim_create_buf(false, true)
    local pile = load()

    pile.add({
      buffers = {
        a,
        a,
        { buf = scratch, path = "", display_name = "[Scratch]" },
        { buf = scratch, path = tmpdir .. "/missing.lua", display_name = "missing.lua" },
      },
    })

    assert.same({ a.path }, added)
    assert.equals(1, #notices)
    assert.truthy(notices[1]:find("Skipped 2", 1, true))
    assert.truthy(notices[1]:find("[Scratch]", 1, true))
  end)

  it("does not add a chat buffer", function()
    local chat = file_buffer("chat.md")
    vim.b[chat.buf].vibing_is_chat_buffer = true
    load().add({ buffers = { chat } })
    assert.same({}, added)
    assert.truthy(notices[1]:find("chat.md", 1, true))
  end)

  it("warns when nothing is selected", function()
    load().add(nil)
    assert.same({}, added)
    assert.equals(1, #notices)
  end)
end)
