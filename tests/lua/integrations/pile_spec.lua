local Config = require("vibing.config")
local Events = require("vibing.core.events")

describe("pile integration", function()
  local statuses
  local original_loaded_api
  local original_loaded_status
  local original_preload_api

  local function fake_api()
    local api = { entry = nil, refreshes = 0 }
    api.register_mark_provider = function(name, fn)
      api.entry = { name = name, fn = fn }
    end
    api.unregister_mark_provider = function() end
    api.refresh = function()
      api.refreshes = api.refreshes + 1
    end
    return api
  end

  local function load()
    return require("vibing.integrations.pile")
  end

  local function with_fake_api()
    local api = fake_api()
    package.loaded["pile"] = api
    local pile = load()
    pile.setup()
    return api, pile
  end

  before_each(function()
    original_loaded_api = package.loaded["pile"]
    original_loaded_status = package.loaded["vibing.presentation.chat.modules.chat_status"]
    original_preload_api = package.preload["pile"]

    package.loaded["pile"] = nil
    package.preload["pile"] = function()
      error("pile.nvim is not installed")
    end
    package.loaded["vibing.integrations.pile"] = nil
    statuses = {}
    package.loaded["vibing.presentation.chat.modules.chat_status"] = {
      get = function(bufnr)
        return statuses[bufnr]
      end,
    }
    Config.setup({})
  end)

  after_each(function()
    package.loaded["pile"] = original_loaded_api
    package.loaded["vibing.presentation.chat.modules.chat_status"] = original_loaded_status
    package.preload["pile"] = original_preload_api
    package.loaded["vibing.integrations.pile"] = nil
    pcall(vim.api.nvim_del_augroup_by_name, "VibingPileIntegration")
    Config.setup({})
  end)

  it("does nothing when pile is unavailable", function()
    assert.is_false(pcall(require, "pile"))
    local pile = load()

    assert.has_no.errors(function()
      pile.setup()
      pile.sync(vim.api.nvim_create_buf(false, true))
    end)
  end)

  it("ignores an older pile without the mark functions", function()
    local registered = false
    package.loaded["pile"] = {
      register_mark_provider = function()
        registered = true
      end,
      unregister_mark_provider = function() end,
    }
    local pile = load()

    pile.setup()

    assert.is_false(registered)
  end)

  it("registers the vibing provider once", function()
    local api, pile = with_fake_api()
    pile.setup()
    assert.equals("vibing", api.entry.name)
    assert.is_function(api.entry.fn)
  end)

  it("ignores a registration pile declined", function()
    local api = fake_api()
    api.register_mark_provider = function()
      return false, "the name is reserved"
    end
    package.loaded["pile"] = api
    local pile = load()
    pile.setup()
    statuses[vim.api.nvim_create_buf(false, true)] = "error"
    for bufnr in pairs(statuses) do
      pile.sync(bufnr)
    end

    assert.equals(0, api.refreshes)
  end)

  it("marks a chat in every status, idle included", function()
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)
    for _, status in ipairs({ "idle", "responding", "waiting_approval", "asked_question", "error" }) do
      statuses[bufnr] = status
      pile.sync(bufnr)
      assert.is_not_nil(pile.MARKS[status])
      assert.same(pile.MARKS[status], api.entry.fn({ buf = bufnr }))
    end
    assert.same({ text = "○", hl = "Comment" }, pile.MARKS.idle)
  end)

  it("marks nothing for a buffer that is not a chat", function()
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    pile.sync(bufnr)
    assert.is_nil(api.entry.fn({ buf = bufnr }))

    statuses[bufnr] = "idle"
    pile.sync(bufnr)
    statuses[bufnr] = nil
    pile.sync(bufnr)
    assert.is_nil(api.entry.fn({ buf = bufnr }))
  end)

  it("hides the idle mark when marks.idle is false, and only that one", function()
    Config.setup({ integrations = { pile = { marks = { idle = false } } } })
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "idle"
    pile.sync(bufnr)
    assert.is_nil(api.entry.fn({ buf = bufnr }))

    statuses[bufnr] = "error"
    pile.sync(bufnr)
    assert.same(pile.MARKS.error, api.entry.fn({ buf = bufnr }))
  end)

  it("lets the configuration override the idle mark", function()
    Config.setup({ integrations = { pile = { marks = { idle = { text = "-", hl = "NonText" } } } } })
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "idle"
    pile.sync(bufnr)
    assert.same({ text = "-", hl = "NonText" }, api.entry.fn({ buf = bufnr }))
  end)

  it("rejects a mark that is neither a table nor false", function()
    assert.has_error(function()
      Config.setup({ integrations = { pile = { marks = { idle = true } } } })
    end)
  end)

  it("uses a glyph that is neither pile's modified dot nor a git letter", function()
    local _, pile = with_fake_api()
    local seen = {}
    for _, mark in pairs(pile.MARKS) do
      assert.is_not.equals("●", mark.text)
      assert.is_not.equals("?", mark.text)
      assert.equals(1, vim.fn.strdisplaywidth(mark.text))
      assert.is_nil(seen[mark.text])
      seen[mark.text] = true
    end
  end)

  it("lets the configuration override a mark's text and highlight", function()
    Config.setup({
      integrations = { pile = { marks = { responding = { text = "R", hl = "Title" }, error = { hl = "ErrorMsg" } } } },
    })
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "responding"
    pile.sync(bufnr)
    assert.same({ text = "R", hl = "Title" }, api.entry.fn({ buf = bufnr }))

    statuses[bufnr] = "error"
    pile.sync(bufnr)
    assert.same({ text = pile.MARKS.error.text, hl = "ErrorMsg" }, api.entry.fn({ buf = bufnr }))
  end)

  it("asks pile to redraw only when the mark changes", function()
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "responding"
    pile.sync(bufnr)
    pile.sync(bufnr)
    assert.equals(1, api.refreshes)

    statuses[bufnr] = "error"
    pile.sync(bufnr)
    assert.equals(2, api.refreshes)

    statuses[bufnr] = "idle"
    pile.sync(bufnr)
    pile.sync(bufnr)
    assert.equals(3, api.refreshes)
  end)

  it("drops a buffer's mark when it is forgotten", function()
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "error"
    pile.sync(bufnr)
    pile.forget(bufnr)

    assert.is_nil(api.entry.fn({ buf = bufnr }))
    local refreshes = api.refreshes
    pile.forget(bufnr)
    assert.equals(refreshes, api.refreshes)
  end)

  it("re-syncs a chat when its turn finishes", function()
    local api, pile = with_fake_api()
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "waiting_approval"
    pile.sync(bufnr)
    statuses[bufnr] = "error"

    Events.emit_response_done(bufnr)

    assert.same(pile.MARKS.error, api.entry.fn({ buf = bufnr }))
  end)

  it("re-syncs a chat when the CLI resolves its own approval request", function()
    local api, pile = with_fake_api()
    local Native = require("vibing.infrastructure.rpc.pending_native_approvals")
    local bufnr = vim.api.nvim_create_buf(false, true)

    statuses[bufnr] = "waiting_approval"
    pile.sync(bufnr)
    Native.open({
      request_id = "req-pile",
      chat_bufnr = bufnr,
      respond = function() end,
      refusal = "decline",
    })
    statuses[bufnr] = "responding"

    assert.is_true(Native.forget("req-pile"))

    assert.same(pile.MARKS.responding, api.entry.fn({ buf = bufnr }))
  end)

  it("forgets unloaded and deleted buffers", function()
    local api, pile = with_fake_api()
    local unloaded = vim.api.nvim_create_buf(false, true)
    local deleted = vim.api.nvim_create_buf(false, true)
    statuses[unloaded] = "error"
    statuses[deleted] = "error"
    pile.sync(unloaded)
    pile.sync(deleted)
    vim.cmd("bunload " .. unloaded)
    vim.api.nvim_buf_delete(deleted, { force = true })
    assert.is_nil(api.entry.fn({ buf = unloaded }))
    assert.is_nil(api.entry.fn({ buf = deleted }))
  end)

  it("registers nothing when integrations.pile.enabled is false", function()
    Config.setup({ integrations = { pile = { enabled = false } } })
    local api = fake_api()
    package.loaded["pile"] = api
    load().setup()
    assert.is_nil(api.entry)
  end)
end)
