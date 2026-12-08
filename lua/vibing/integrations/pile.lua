local Events = require("vibing.core.events")

local M = {}

M.PROVIDER = "vibing"

M.MARKS = {
  idle = { text = "○", hl = "Comment" },
  responding = { text = "⟳", hl = "DiagnosticInfo" },
  waiting_approval = { text = "◐", hl = "DiagnosticWarn" },
  asked_question = { text = "◆", hl = "DiagnosticHint" },
  error = { text = "✖", hl = "DiagnosticError" },
}

local function mark_for(status)
  local default = M.MARKS[status]
  if not default then
    return nil
  end
  local override = vim.tbl_get(require("vibing.config").get(), "integrations", "pile", "marks", status)
  if override == false then
    return nil
  end
  return override and vim.tbl_extend("force", default, override) or default
end

local state = {}
local registered_api = nil

local function pile_api()
  local ok, api = pcall(require, "pile")
  if not ok or type(api) ~= "table" then
    return nil
  end
  for _, name in ipairs({ "register_mark_provider", "unregister_mark_provider", "refresh" }) do
    if type(api[name]) ~= "function" then
      return nil
    end
  end
  return api
end

local function provider(buffer)
  return mark_for(state[buffer.buf])
end

local function refresh()
  if registered_api then
    pcall(registered_api.refresh)
  end
end

function M.sync(bufnr)
  if not registered_api then
    return
  end

  local status = require("vibing.presentation.chat.modules.chat_status").get(bufnr)
  if not M.MARKS[status] then
    status = nil
  end
  if state[bufnr] == status then
    return
  end

  state[bufnr] = status
  refresh()
end

function M.forget(bufnr)
  if not state[bufnr] then
    return
  end

  state[bufnr] = nil
  refresh()
end

function M.setup()
  local config = require("vibing.config").get()
  if vim.tbl_get(config, "integrations", "pile", "enabled") == false or registered_api then
    return
  end

  local api = pile_api()
  if not api then
    return
  end

  local called, registered = pcall(api.register_mark_provider, M.PROVIDER, provider)
  if not called or registered == false then
    return
  end
  registered_api = api

  local group = vim.api.nvim_create_augroup("VibingPileIntegration", { clear = true })
  Events.on_response_done(group, "pile marks", M.sync)
  vim.api.nvim_create_autocmd({ "BufDelete", "BufUnload", "BufWipeout" }, {
    group = group,
    callback = function(event)
      M.forget(event.buf)
    end,
  })
end

return M
