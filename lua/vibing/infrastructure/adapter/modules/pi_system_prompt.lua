--- What a Pi run is told through `--append-system-prompt`.
---
--- Pi has a system-prompt channel, so the policies that other CLIs without one prepend to every
--- prompt travel here once per process: the block is constant for a chat, which keeps Pi's cached
--- prefix stable (#469). The `nvim_*` tools are named only when the bundled MCP server was
--- registered for this run, as `handbook/ADAPTER_DEVELOPMENT.md` requires.
--- @module vibing.infrastructure.adapter.modules.pi_system_prompt

local AskUserQuestionInstructions = require("vibing.infrastructure.adapter.modules.ask_user_question_instructions")
local BackgroundJobInstructions = require("vibing.infrastructure.adapter.modules.background_job_instructions")
local PiMcpServers = require("vibing.infrastructure.adapter.modules.pi_mcp_servers")
local worktree_constants = require("vibing.core.constants.worktree")

local M = {}

--- @param opts Vibing.AdapterOpts
--- @param config Vibing.Config
--- @return string[]
function M.lines(opts, config)
  local tool = PiMcpServers.bundled_reachable(opts, config)
  local lines = {
    "When creating a git worktree for isolated work, place it under "
      .. worktree_constants.DIR
      .. "<branch-name>/ at the repository root.",
  }
  vim.list_extend(lines, BackgroundJobInstructions.lines(tool))
  vim.list_extend(lines, AskUserQuestionInstructions.lines(tool))
  vim.list_extend(lines, AskUserQuestionInstructions.chat_buffer_lines(opts.chat_bufnr))
  if tool then
    table.insert(
      lines,
      "The editor the user is looking at is reachable through the vibing-nvim MCP tools "
        .. "(nvim_list_windows, nvim_win_open_file, nvim_set_cursor, nvim_highlight_range, "
        .. "nvim_load_buffer, nvim_annotate). When the user asks to see code, open it in a window "
        .. "that is not the chat and point at the range, then explain in the chat. Call "
        .. "nvim_list_windows first and carry its winnr through the later calls."
    )
  end
  return lines
end

--- @param ctx Vibing.RequestContext
--- @return string[]
function M.args(ctx)
  return { "--append-system-prompt", table.concat(M.lines(ctx.opts, ctx.config), "\n\n") }
end

return M
