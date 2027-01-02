local M = {}

-- Load all handlers
local buffer = require("vibing.infrastructure.rpc.handlers.buffer")
local cursor = require("vibing.infrastructure.rpc.handlers.cursor")
local window = require("vibing.infrastructure.rpc.handlers.window")
local lsp = require("vibing.infrastructure.rpc.handlers.lsp")
local execute = require("vibing.infrastructure.rpc.handlers.execute")
local highlight = require("vibing.infrastructure.rpc.handlers.highlight")
local annotations = require("vibing.infrastructure.rpc.handlers.annotations")
local message = require("vibing.infrastructure.rpc.handlers.message")
local chat = require("vibing.infrastructure.rpc.handlers.chat")
local permission = require("vibing.infrastructure.rpc.handlers.permission")
local permission_prompt = require("vibing.infrastructure.rpc.handlers.permission_prompt")
local prompt = require("vibing.infrastructure.rpc.handlers.prompt")
local rate_limit = require("vibing.infrastructure.rpc.handlers.rate_limit")
local qflist = require("vibing.infrastructure.rpc.handlers.qflist")
local dap = require("vibing.infrastructure.rpc.handlers.dap")
local notify = require("vibing.infrastructure.rpc.handlers.notify")
local job = require("vibing.infrastructure.rpc.handlers.job")
local pile = require("vibing.infrastructure.rpc.handlers.pile")
local project = require("vibing.infrastructure.rpc.handlers.project")

-- Export all handlers
M.buf_get_lines = buffer.buf_get_lines
M.buf_set_lines = buffer.buf_set_lines
M.get_current_file = buffer.get_current_file
M.list_buffers = buffer.list_buffers
M.load_buffer = buffer.load_buffer

M.get_cursor_position = cursor.get_cursor_position
M.set_cursor_position = cursor.set_cursor_position
M.get_visual_selection = cursor.get_visual_selection

M.list_windows = window.list_windows
M.get_window_info = window.get_window_info
M.get_window_view = window.get_window_view
M.list_tabpages = window.list_tabpages
M.set_window_width = window.set_window_width
M.set_window_height = window.set_window_height
M.focus_window = window.focus_window
M.win_set_buf = window.win_set_buf
M.win_open_file = window.win_open_file

M.lsp_definition = lsp.lsp_definition
M.lsp_references = lsp.lsp_references
M.lsp_hover = lsp.lsp_hover
M.diagnostics_get = lsp.diagnostics_get
M.lsp_document_symbols = lsp.lsp_document_symbols
M.lsp_type_definition = lsp.lsp_type_definition
M.lsp_call_hierarchy_incoming = lsp.lsp_call_hierarchy_incoming
M.lsp_call_hierarchy_outgoing = lsp.lsp_call_hierarchy_outgoing

M.execute = execute.execute

M.highlight_range = highlight.highlight_range
M.clear_highlight = highlight.clear_highlight

M.annotate = annotations.annotate
M.clear_annotations = annotations.clear_annotations

M.send_message = message.send_message

M.create_chat = chat.create_chat
M.answer_approval = chat.answer_approval
M.list_chats = chat.list_chats
M.chat_conflicts = chat.chat_conflicts
M.list_profiles = chat.list_profiles

M.check_tool_permission = permission.check_tool_permission
M.permission_prompt = permission_prompt.permission_prompt

M.ask_question = prompt.ask_question
M.request_approval = prompt.request_approval

M.stop_failure = rate_limit.stop_failure

M.set_qflist = qflist.set_qflist

M.dap_get_state = dap.dap_get_state
M.dap_get_stack_trace = dap.dap_get_stack_trace
M.dap_get_variables = dap.dap_get_variables
M.dap_set_breakpoint = dap.dap_set_breakpoint
M.dap_evaluate = dap.dap_evaluate

M.notify = notify.notify

M.project_plan = project.project_plan
M.project_status = project.project_status
M.project_report = project.project_report

M.job_start = job.job_start
M.job_status = job.job_status
M.job_list = job.job_list
M.job_stop = job.job_stop
M.job_wait = job.job_wait

M.pile_groups = pile.pile_groups
M.pile_set_group = pile.pile_set_group

return M
