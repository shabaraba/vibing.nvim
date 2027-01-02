import * as buffer from './buffer.js';
import * as cursor from './cursor.js';
import * as execute from './execute.js';
import * as window from './window.js';
import * as lsp from './lsp.js';
import * as instances from './instances.js';
import * as chat from './chat.js';
import * as highlight from './highlight.js';
import * as annotations from './annotations.js';
import * as qflist from './qflist.js';
import * as dap from './dap.js';
import * as jobs from './jobs.js';
import * as sessions from './sessions.js';
import * as permission from './permission.js';
import * as prompts from './prompts.js';
import * as pile from './pile.js';
import * as project from './project.js';

export const handlers: Record<string, (args: any) => Promise<any>> = {
  nvim_session_search: sessions.handleSessionSearch,
  nvim_session_read: sessions.handleSessionRead,
  // Buffer operations
  nvim_get_buffer: buffer.handleGetBuffer,
  nvim_set_buffer: buffer.handleSetBuffer,
  nvim_get_info: buffer.handleGetInfo,
  nvim_list_buffers: buffer.handleListBuffers,
  nvim_load_buffer: buffer.handleLoadBuffer,

  // Cursor operations
  nvim_get_cursor: cursor.handleGetCursor,
  nvim_set_cursor: cursor.handleSetCursor,
  nvim_get_visual_selection: cursor.handleGetVisualSelection,

  // Execute
  nvim_execute: execute.handleExecute,

  // Window operations
  nvim_list_windows: window.handleListWindows,
  nvim_get_window_info: window.handleGetWindowInfo,
  nvim_get_window_view: window.handleGetWindowView,
  nvim_list_tabpages: window.handleListTabpages,
  nvim_set_window_size: window.handleSetWindowSize,
  nvim_focus_window: window.handleFocusWindow,
  nvim_win_set_buf: window.handleWinSetBuf,
  nvim_win_open_file: window.handleWinOpenFile,

  // LSP operations
  nvim_lsp: lsp.handleLsp,

  // Instance management
  nvim_list_instances: instances.handleListInstances,

  // Chat operations
  nvim_chat_create: chat.handleChatCreate,
  nvim_chat_send_message: chat.handleChatSendMessage,
  nvim_chat_answer_approval: chat.handleChatAnswerApproval,
  nvim_chat_list: chat.handleChatList,
  nvim_chat_conflicts: chat.handleChatConflicts,

  // Highlighting
  nvim_highlight_range: highlight.handleHighlightRange,
  nvim_clear_highlight: highlight.handleClearHighlight,

  // Annotations
  nvim_annotate: annotations.handleAnnotate,
  nvim_clear_annotations: annotations.handleClearAnnotations,
  // Quickfix
  nvim_set_qflist: qflist.handleSetQflist,

  // Debugger (nvim-dap)
  nvim_dap_inspect: dap.handleDapInspect,
  nvim_dap_set_breakpoint: dap.handleDapSetBreakpoint,
  nvim_dap_evaluate: dap.handleDapEvaluate,

  // Neovim-owned background jobs
  nvim_job_start: jobs.handleJobStart,
  nvim_job_status: jobs.handleJobStatus,
  nvim_job_list: jobs.handleJobList,
  nvim_job_stop: jobs.handleJobStop,
  nvim_job_wait: jobs.handleJobWait,

  // The target of `--permission-prompt-tool`; called by the CLI, never by a model
  nvim_permission_prompt: permission.handlePermissionPrompt,

  // Prompts the model raises as queued tool calls; the call returns before the user answers
  nvim_ask_question: prompts.handleAskQuestion,
  nvim_request_approval: prompts.handleRequestApproval,

  // pile.nvim groups
  nvim_pile_groups: pile.handlePileGroups,
  nvim_pile_set_group: pile.handlePileSetGroup,

  // Projects
  nvim_project_plan: project.handleProjectPlan,
  nvim_project_status: project.handleProjectStatus,
  nvim_project_report: project.handleProjectReport,
};
