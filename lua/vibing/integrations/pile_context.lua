local M = {}

M.ACTION = "vibing.add-context"
M.DEFAULT_KEYS = "gC"

local registered_api = nil

local function pile_api()
  local ok, api = pcall(require, "pile")
  if not ok or type(api) ~= "table" then
    return nil
  end
  for _, name in ipairs({ "register_action", "unregister_action" }) do
    if type(api[name]) ~= "function" then
      return nil
    end
  end
  return api
end

local function skip_reason(buffer)
  local bufnr = buffer.buf
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return "invalid"
  end
  local path = buffer.path
  if type(path) ~= "string" or path == "" or vim.bo[bufnr].buftype ~= "" then
    return "no file"
  end
  if require("vibing.infrastructure.storage.frontmatter").is_vibing_chat_buffer(bufnr) then
    return "chat"
  end
  if vim.fn.filereadable(path) == 0 then
    return "unreadable"
  end
  return nil
end

---@param buffers table[]
---@return string[] paths
---@return string[] skipped
function M.partition(buffers)
  local paths, skipped, seen = {}, {}, {}
  for _, buffer in ipairs(buffers or {}) do
    local reason = skip_reason(buffer)
    if not reason then
      if not seen[buffer.path] then
        seen[buffer.path] = true
        paths[#paths + 1] = buffer.path
      end
    elseif reason ~= "invalid" then
      local label = buffer.display_name or buffer.path
      if type(label) ~= "string" or label == "" then
        label = "[No Name]"
      end
      skipped[#skipped + 1] = label
    end
  end
  return paths, skipped
end

---@param selection table? pile's `{ buffers, group }`
function M.add(selection)
  local Notify = require("vibing.core.utils.notify")
  local paths, skipped = M.partition(selection and selection.buffers)

  if #paths > 0 then
    require("vibing.application.context.manager").add(paths)
    require("vibing.presentation.context.controller")._update_chat_context_if_open()
  end

  if #skipped > 0 then
    Notify.warn(
      string.format("Skipped %d buffer(s) without a readable file: %s", #skipped, table.concat(skipped, ", ")),
      "Context"
    )
  elseif #paths == 0 then
    Notify.warn("No buffer selected", "Context")
  end
end

local function configured_keys()
  local keys = vim.tbl_get(require("vibing.config").get(), "integrations", "pile", "context", "keys")
  if keys == nil then
    return M.DEFAULT_KEYS
  end
  return keys or nil
end

local function unregister()
  if registered_api then
    pcall(registered_api.unregister_action, M.ACTION)
    registered_api = nil
  end
end

function M.setup()
  unregister()
  if vim.tbl_get(require("vibing.config").get(), "integrations", "pile", "enabled") == false then
    return
  end

  local keys = configured_keys()
  if not keys then
    return
  end

  local api = pile_api()
  if not api then
    return
  end

  local called, ok = pcall(api.register_action, M.ACTION, {
    keys = keys,
    modes = { "n", "x" },
    desc = "Add to vibing context",
    fn = M.add,
  })
  if called and ok ~= false then
    registered_api = api
  else
    require("vibing.core.utils.notify").warn("pile.nvim refused the sidebar action: " .. tostring(ok), "pile")
  end
end

return M
