--- Pi's extension UI sub-protocol, answered with Neovim's own prompts.
---
--- An extension in RPC mode asks the client for a choice with `extension_ui_request` and blocks
--- until an `extension_ui_response` with the same id arrives. Dialog methods (`select`, `confirm`,
--- `input`, `editor`) are shown with `vim.ui`; fire-and-forget methods (`notify`) become a
--- notification. Anything else is ignored, which Pi allows. A dismissed prompt answers
--- `cancelled`, the value Pi treats the same as an expired timeout.
--- @module vibing.infrastructure.adapter.modules.pi_extension_ui

local Process = require("vibing.infrastructure.adapter.modules.duplex_process")

local M = {}

local LEVELS = {
  info = vim.log.levels.INFO,
  warning = vim.log.levels.WARN,
  error = vim.log.levels.ERROR,
}

local YES, NO = "Yes", "No"

--- @param msg table
--- @return string
local function heading(msg)
  if type(msg.message) == "string" and msg.message ~= "" then
    return tostring(msg.title or "Pi") .. "\n" .. msg.message
  end
  return tostring(msg.title or "Pi")
end

--- @type table<string, fun(msg: table, reply: fun(fields: table))>
local dialogs = {
  select = function(msg, reply)
    vim.ui.select(msg.options or {}, { prompt = heading(msg) }, function(choice)
      reply(choice and { value = choice } or { cancelled = true })
    end)
  end,
  confirm = function(msg, reply)
    vim.ui.select({ YES, NO }, { prompt = heading(msg) }, function(choice)
      reply(choice and { confirmed = choice == YES } or { cancelled = true })
    end)
  end,
  input = function(msg, reply)
    vim.ui.input({ prompt = heading(msg) .. ": ", default = msg.placeholder }, function(value)
      reply(value and { value = value } or { cancelled = true })
    end)
  end,
  editor = function(msg, reply)
    vim.ui.input({ prompt = heading(msg) .. ": ", default = msg.prefill }, function(value)
      reply(value and { value = value } or { cancelled = true })
    end)
  end,
}

--- @param record table the duplex process record
--- @param msg table a decoded `extension_ui_request`
--- @param on_write_failure fun(reason: string) the process stopped accepting input
function M.handle(record, msg, on_write_failure)
  if msg.method == "notify" then
    vim.notify(tostring(msg.message or ""), LEVELS[msg.notifyType] or vim.log.levels.INFO, { title = "Pi" })
    return
  end

  local dialog = dialogs[msg.method]
  if not dialog or type(msg.id) ~= "string" then
    return
  end
  dialog(msg, function(fields)
    local response = vim.tbl_extend("force", { type = "extension_ui_response", id = msg.id }, fields)
    if not Process.write(record, response) then
      on_write_failure("Could not answer a Pi extension dialog.")
    end
  end)
end

return M
