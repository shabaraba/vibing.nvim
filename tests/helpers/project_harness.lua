vim.opt.runtimepath:prepend(vim.fn.getcwd())

local ChatBuffers = require("tests.helpers.chat_buffers")
local ChatLocator = require("vibing.application.chat.chat_locator")
local Events = require("vibing.core.events")
local Handler = require("vibing.infrastructure.rpc.handlers.project")
local MessageHandler = require("vibing.infrastructure.rpc.handlers.message")
local MessageQueue = require("vibing.application.chat.message_queue")
local Notifier = require("vibing.application.chat.completion_notifier")
local Store = require("vibing.infrastructure.storage.project_store")
local Supervisor = require("vibing.application.project.supervisor")
local TaskPlan = require("vibing.domain.project.task_plan")

local M = { NAME = "auth" }

local original = {}

function M.git(cwd, ...)
  local result = vim.system({ "git", ... }, { cwd = cwd, text = true }):wait()
  assert.equals(0, result.code, result.stderr)
end

function M.init_repo(path)
  vim.fn.mkdir(path, "p") -- mkdir-ok: below tempname()
  M.git(path, "init", "-q")
  vim.fn.writefile({ "hello" }, path .. "/file.txt")
  M.git(path, "add", "file.txt")
  M.git(path, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "init")
end

function M.task(id, fields)
  return vim.tbl_extend("force", { id = id, title = "Title of " .. id, brief = "Brief of " .. id }, fields or {})
end

function M.plan(tasks, cancel)
  return Handler.project_plan({ from_bufnr = M.coordinator, tasks = tasks, cancel = cancel })
end

function M.stored(id)
  return TaskPlan.by_id(Store.load(M.NAME).tasks)[id]
end

function M.wait_until(condition, what)
  assert.is_true(vim.wait(5000, condition, 10), "timed out waiting for " .. what)
end

function M.wait_for_workers(count)
  M.wait_until(function()
    return #M.sent == count
  end, count .. " workers, got " .. #M.sent)
end

function M.worker_of(id)
  return vim.iter(M.sent):find(function(worker)
    return select(2, Supervisor.membership(worker.bufnr)) == id
  end)
end

function M.chat_of(worker)
  return require("vibing.presentation.chat.view").get_chat_buffer(worker.bufnr)
end

function M.report(worker, status)
  return Handler.project_report({ from_bufnr = worker.bufnr, status = status, summary = "Summary: " .. status })
end

function M.finish_turn(worker)
  Events.emit_response_done(worker.bufnr)
end

function M.setup()
  original.cwd = vim.fn.getcwd()
  original.send = MessageHandler.send_message
  original.notice = MessageQueue.enqueue_notice
  original.retry = Notifier.retry_delivery
  original.input = vim.ui.input
  M.sent, M.notices = {}, {}

  M.root = vim.fn.tempname()
  M.init_repo(M.root)
  vim.cmd.cd(M.root)
  ChatBuffers.setup()
  Supervisor.setup()

  MessageHandler.send_message = function(params)
    table.insert(M.sent, params)
  end
  MessageQueue.enqueue_notice = function(bufnr, body, passive)
    table.insert(M.notices, { bufnr = bufnr, body = body, passive = passive })
    return true
  end
  Notifier.retry_delivery = function() end

  vim.ui.input = function(_, on_confirm)
    on_confirm("Move sessions to Redis")
  end
  vim.cmd.VibingProject(M.NAME)
  M.coordinator = ChatLocator.open(Store.load(M.NAME).coordinator)
end

function M.teardown()
  vim.cmd.cd(M.root)
  Store.update(M.NAME, function(project)
    for _, task in ipairs(project.tasks) do
      task.status = "cancelled"
    end
  end)
  MessageHandler.send_message = original.send
  MessageQueue.enqueue_notice = original.notice
  Notifier.retry_delivery = original.retry
  vim.ui.input = original.input
  vim.cmd("silent! tabonly")
  vim.cmd("silent! only")
  vim.api.nvim_create_augroup("VibingProjectSupervisor", { clear = true })
  ChatBuffers.reset()
  vim.cmd.cd(original.cwd)
end

return M
