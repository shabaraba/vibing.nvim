local notify = require("vibing.core.utils.notify")

---@class Vibing.SlashCommand
---@field name string
---@field handler fun(args: string[], chat_buffer: Vibing.ChatBuffer): boolean
---@field description string
---@field file_path string? カスタムコマンドの定義ファイル（ビルトインには無い）
---@field plugin_name string? プラグイン由来のときその名前

---@class Vibing.CommandRegistry
local M = {}

---@type table<string, Vibing.SlashCommand>
M.commands = {}

---@type table<string, Vibing.SlashCommand>
M.custom_commands = {}

---カスタムコマンドはsetup()ではなく初回利用時にスキャンする。
---スキャンはプロジェクト・ユーザー・インストール済み全プラグインの .claude/commands/*.md を
---全文読み込みするため、実測で ~32ms の setup() のうち ~13ms を占めていた。チャットを一度も
---開かないセッションはスラッシュコマンドを解決しないので、その分は丸ごと不要なコストになる。
local custom_loaded = false

---M.custom_commands にスキャン結果が入っていることを保証する
local function ensure_custom_loaded()
  if custom_loaded then
    return
  end
  -- スキャンが失敗しても再試行しない。ここはキー入力ごとの補完経路から呼ばれるので、
  -- 失敗のたびに数十msのI/Oを繰り返すほうが、カスタムコマンドが無いことより害が大きい。
  custom_loaded = true

  local custom_commands = require("vibing.application.chat.custom_commands")
  for _, custom_cmd in ipairs(custom_commands.get_all()) do
    M.register_custom(custom_cmd)
  end
end

---カスタムコマンドを再スキャンして登録し直す（:VibingReloadCommands）
function M.reload_custom()
  require("vibing.application.chat.custom_commands").clear_cache()
  -- `gd` の定義ジャンプが見るインストール済みプラグインの一覧も同じ事象で古くなる
  require("vibing.infrastructure.plugins.installed_plugins").clear_cache()
  M.custom_commands = {}
  custom_loaded = false
  ensure_custom_loaded()
end

---@param command Vibing.SlashCommand
function M.register(command)
  M.commands[command.name] = command
end

---@param message string
---@return boolean
function M.is_command(message)
  return message:match("^/%w+") ~= nil
end

---@param message string
---@return string?
---@return string[]
function M.parse(message)
  local trimmed = vim.trim(message)
  if not trimmed:match("^/") then
    return nil, {}
  end

  local without_slash = trimmed:sub(2)

  local command_name = without_slash:match("^(%S+)")
  if not command_name then
    return nil, {}
  end

  local args_string = without_slash:sub(#command_name + 1):match("^%s*(.*)$")
  if not args_string or args_string == "" then
    return command_name, {}
  end

  local args = {}
  local current_arg = ""
  local paren_depth = 0

  for i = 1, #args_string do
    local char = args_string:sub(i, i)

    if char == "(" then
      paren_depth = paren_depth + 1
      current_arg = current_arg .. char
    elseif char == ")" then
      paren_depth = math.max(0, paren_depth - 1)
      current_arg = current_arg .. char
    elseif char:match("%s") and paren_depth == 0 then
      if current_arg ~= "" then
        table.insert(args, current_arg)
        current_arg = ""
      end
    else
      current_arg = current_arg .. char
    end
  end

  if current_arg ~= "" then
    table.insert(args, current_arg)
  end

  return command_name, args
end

---@param message string
---@param chat_buffer Vibing.ChatBuffer
---@return boolean handled コマンドとして処理されたか
---@return string? expanded_message カスタムコマンドの場合、展開されたメッセージ
function M.execute(message, chat_buffer)
  local command_name, args = M.parse(message)

  if not command_name then
    return false, nil
  end

  local command = M.commands[command_name]
  local is_custom = false

  if not command then
    ensure_custom_loaded()
    command = M.custom_commands[command_name]
    is_custom = command ~= nil
  end

  if not command then
    return false, nil
  end

  local success, result, expanded = pcall(command.handler, args, chat_buffer)
  if not success then
    notify.error(string.format("Command error: %s", result))
    return true, nil
  end

  -- カスタムコマンドの場合、展開されたメッセージを返す
  if is_custom then
    return true, expanded
  end

  if type(expanded) == "string" then
    return true, expanded
  end

  return true, nil
end

---@return Vibing.SlashCommand[]
function M.list()
  local list = {}
  for _, command in pairs(M.commands) do
    table.insert(list, command)
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

---@param content string
---@return boolean
local function has_argument_placeholders(content)
  return content:match("%$ARGUMENTS") ~= nil
    or content:match("{{ARGUMENTS}}") ~= nil
    or content:match("{{%d+}}") ~= nil
end

---カスタムコマンドのテンプレートを展開
---@param custom_cmd Vibing.CustomCommand
---@param args string[]
---@return string? expanded_message 展開されたメッセージ（エラー時はnil）
local function expand_custom_command(custom_cmd, args)
  local message = custom_cmd.content

  local all_args = table.concat(args, " ")

  message = message:gsub("%$ARGUMENTS", function() return all_args end)
  message = message:gsub("{{ARGUMENTS}}", function() return all_args end)

  for i, arg in ipairs(args) do
    message = message:gsub("{{" .. i .. "}}", function() return arg end)
  end

  if vim.trim(message) == "" then
    notify.error(string.format("Custom command /%s produced empty prompt", custom_cmd.name))
    return nil
  end

  return message
end

---@param custom_cmd Vibing.CustomCommand
function M.register_custom(custom_cmd)
  local requires_args = has_argument_placeholders(custom_cmd.content)

  M.custom_commands[custom_cmd.name] = {
    name = custom_cmd.name,
    ---@return boolean handled
    ---@return string? expanded_message
    handler = function(args, chat_buffer)
      if requires_args and #args == 0 then
        notify.warn(string.format("/%s requires an argument. Usage: /%s <args>", custom_cmd.name, custom_cmd.name))
        return true, nil
      end

      local expanded = expand_custom_command(custom_cmd, args)
      return true, expanded
    end,
    description = custom_cmd.description,
    source = custom_cmd.source,
    requires_args = requires_args,
    -- スキャン結果が持っている出所をここで落とさない。`file_path` は `gd` が定義ファイルを
    -- 開くために、`plugin_name` は補完の2列目のために読まれる（後者は落ちていたので
    -- completion/providers/commands.lua の該当分岐が常にnilだった）
    file_path = custom_cmd.file_path,
    plugin_name = custom_cmd.plugin_name,
  }
end

---@return table<string, Vibing.SlashCommand>
function M.list_all()
  ensure_custom_loaded()

  local all = {}

  for name, cmd in pairs(M.commands) do
    all[name] = vim.tbl_extend("force", cmd, { source = "builtin" })
  end

  for name, cmd in pairs(M.custom_commands) do
    all[name] = cmd
  end

  return all
end

---@param command_name string
---@return string[]?
function M.get_argument_completions(command_name, agent)
  local Modes = require("vibing.core.constants.modes")
  local ModelCatalog = require("vibing.infrastructure.adapter.models.catalog")
  if command_name == "model" and agent == nil then
    local content = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    local frontmatter = require("vibing.infrastructure.storage.frontmatter").parse(content)
    agent = Modes.resolve_agent(frontmatter, require("vibing.config").get())
  end
  local models = ModelCatalog.all_values()
  if agent == "codex" then
    table.insert(models, 1, "default")
  end
  local completions = {
    permission = Modes.PERMISSION_MODES,
    model = models,
    effort = Modes.EFFORT_VALUES,
    profile = require("vibing.core.constants.profiles").names(require("vibing.config").get()),
  }
  return completions[command_name]
end

return M
