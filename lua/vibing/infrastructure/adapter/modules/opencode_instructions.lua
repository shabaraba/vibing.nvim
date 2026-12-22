--- @module vibing.infrastructure.adapter.modules.opencode_instructions

local AskUserQuestionInstructions = require("vibing.infrastructure.adapter.modules.ask_user_question_instructions")
local BackgroundJobInstructions = require("vibing.infrastructure.adapter.modules.background_job_instructions")
local Notify = require("vibing.core.utils.notify")
local Profiles = require("vibing.core.constants.profiles")
local ProjectPrompt = require("vibing.core.utils.project_system_prompt")
local worktree_constants = require("vibing.core.constants.worktree")

local M = {}

--- @param opts Vibing.AdapterOpts
--- @param config Vibing.Config
--- @param self_server string|nil
--- @return string[]
function M.lines(opts, config, self_server)
  opts = opts or {}
  config = config or {}
  if opts.lightweight then
    return {}
  end

  local tool = self_server ~= nil
  local prefix = tool and (self_server .. "_") or ""
  local lines = {
    "When creating a git worktree for isolated work, place it under "
      .. worktree_constants.DIR
      .. "<branch-name>/ at the repository root.",
  }

  if tool then
    table.insert(
      lines,
      "The vibing-nvim MCP tools are registered as "
        .. prefix
        .. "<tool>; they read and edit the running Neovim instance the user is looking at."
    )
  end

  vim.list_extend(lines, BackgroundJobInstructions.lines(tool))
  vim.list_extend(lines, AskUserQuestionInstructions.lines(tool))
  vim.list_extend(lines, AskUserQuestionInstructions.chat_buffer_lines(opts.chat_bufnr))

  if tool then
    table.insert(
      lines,
      "When the user asks to see code, show it rather than describing where it lives: call "
        .. prefix
        .. "nvim_list_windows to find a window that is not the chat, open the file there with "
        .. prefix
        .. "nvim_win_open_file, move to the line with "
        .. prefix
        .. "nvim_set_cursor, and point at the range with "
        .. prefix
        .. "nvim_highlight_range. Then explain the point in the chat. If the chat is the only "
        .. "window, make one with "
        .. prefix
        .. "nvim_execute and a split command. Skip all of this when the user only wants a path "
        .. "or a name."
    )
    table.insert(
      lines,
      "When reviewing code, put each point next to the code it is about: load the file with "
        .. prefix
        .. "nvim_load_buffer and call "
        .. prefix
        .. "nvim_annotate for every finding, choosing severity info, warn or error. Keep the chat "
        .. "to the overall verdict and the count, and mention that :VibingClearAnnotations removes "
        .. "the notes."
    )
  end

  if opts._subagent_id then
    table.insert(
      lines,
      string.format(
        "This chat buffer is bound to subagent %s. For every user message here, relay it by "
          .. "calling the SendMessage tool with to: '%s' and a 5-10 word summary, then report "
          .. "what that agent answered. Do not answer in its place.",
        opts._subagent_id,
        opts._subagent_id
      )
    )
  end

  if tool and opts.orchestrators and #opts.orchestrators > 0 then
    local named = vim.tbl_map(function(orchestrator)
      return orchestrator.bufnr and string.format("%s (currently buffer %d)", orchestrator.path, orchestrator.bufnr)
        or orchestrator.path
    end, opts.orchestrators)
    local target_clause = #named == 1
        and ("This chat was started by vibing.nvim chat " .. named[1] .. ". Report to it")
      or (
        "This chat was started by more than one vibing.nvim chat: "
        .. table.concat(named, ", ")
        .. ". Report to each of them separately, once per file_path"
      )
    table.insert(
      lines,
      target_clause
        .. " — when the task is done, before you act on something you expect will need "
        .. "approval, and the moment you find you cannot proceed — by calling "
        .. prefix
        .. "nvim_chat_send_message with that file_path, your own chat buffer number as "
        .. "from_bufnr and queue_if_busy: true. Keep the report to a few lines: the "
        .. "conclusion, then only what is unresolved or what you need decided — omit empty "
        .. "parts and do not retell the work or list verification steps; it can read this "
        .. "transcript for the rest, and can be asked the same way if the brief is "
        .. "ambiguous or you get stuck. Do not stop with only a prose report in your own chat "
        .. "buffer — that report is never read unless you also send it. This duty covers "
        .. "orchestrated work: turns whose message opens by naming the chat that sent it, "
        .. "watchdog notices about chats you messaged, and turns that merely resume such "
        .. "work. A turn without any such marker was typed directly by the user into this "
        .. "chat — for those, report only an outcome that affects the orchestrated task, "
        .. "saying the user directed it, and otherwise send no report. See the vibing-worker "
        .. "skill for the full protocol, including what not to touch."
    )
  end

  local project_prompt = ProjectPrompt.read_for_cwd(opts.cwd)
  if project_prompt then
    table.insert(lines, project_prompt)
  end

  local _, profile = Profiles.resolve(opts.profile, config)
  for _, file in ipairs(profile.context_files or {}) do
    local content = ProjectPrompt.read_relative_for_cwd(file, opts.cwd)
    if content then
      table.insert(lines, content)
    else
      Notify.warn(
        string.format("Profile context file %s is missing or empty", file),
        "Chat"
      )
    end
  end

  return lines
end

return M
