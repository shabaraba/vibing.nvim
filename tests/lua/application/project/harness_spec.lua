vim.opt.runtimepath:prepend(vim.fn.getcwd())

local ChatBuffers = require("tests.helpers.chat_buffers")
local ChatLocator = require("vibing.application.chat.chat_locator")
local Events = require("vibing.core.events")
local Git = require("vibing.core.utils.git")
local Handler = require("vibing.infrastructure.rpc.handlers.project")
local MessageHandler = require("vibing.infrastructure.rpc.handlers.message")
local MessageQueue = require("vibing.application.chat.message_queue")
local Notifier = require("vibing.application.chat.completion_notifier")
local RenameSync = require("vibing.application.link.rename_sync")
local Service = require("vibing.application.project.service")
local Store = require("vibing.infrastructure.storage.project_store")
local Supervisor = require("vibing.application.project.supervisor")
local TaskPlan = require("vibing.domain.project.task_plan")

local NAME = "auth"

describe("project harness", function()
  local original = {}
  local root, coordinator, sent, notices

  local function git(cwd, ...)
    local result = vim.system({ "git", ... }, { cwd = cwd, text = true }):wait()
    assert.equals(0, result.code, result.stderr)
  end

  local function init_repo(path)
    vim.fn.mkdir(path, "p") -- mkdir-ok: below tempname()
    git(path, "init", "-q")
    vim.fn.writefile({ "hello" }, path .. "/file.txt")
    git(path, "add", "file.txt")
    git(path, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "init")
  end

  local function task(id, fields)
    return vim.tbl_extend("force", { id = id, title = "Title of " .. id, brief = "Brief of " .. id }, fields or {})
  end

  local function plan(tasks, cancel)
    return Handler.project_plan({ from_bufnr = coordinator, tasks = tasks, cancel = cancel })
  end

  local function stored(id)
    return TaskPlan.by_id(Store.load(NAME).tasks)[id]
  end

  local function wait_until(condition, what)
    assert.is_true(vim.wait(5000, condition, 10), "timed out waiting for " .. what)
  end

  local function wait_for_workers(count)
    wait_until(function()
      return #sent == count
    end, count .. " workers, got " .. #sent)
  end

  local function report(worker, status)
    return Handler.project_report({ from_bufnr = worker.bufnr, status = status, summary = "Summary: " .. status })
  end

  local function finish_turn(worker)
    Events.emit_response_done(worker.bufnr)
  end

  before_each(function()
    original.cwd = vim.fn.getcwd()
    original.send = MessageHandler.send_message
    original.notice = MessageQueue.enqueue_notice
    original.retry = Notifier.retry_delivery
    original.input = vim.ui.input
    sent, notices = {}, {}

    root = vim.fn.tempname()
    init_repo(root)
    vim.cmd.cd(root)
    ChatBuffers.setup()
    Supervisor.setup()

    MessageHandler.send_message = function(params)
      table.insert(sent, params)
    end
    MessageQueue.enqueue_notice = function(bufnr, body, passive)
      table.insert(notices, { bufnr = bufnr, body = body, passive = passive })
      return true
    end
    Notifier.retry_delivery = function() end

    vim.ui.input = function(_, on_confirm)
      on_confirm("Move sessions to Redis")
    end
    vim.cmd.VibingProject(NAME)
    coordinator = ChatLocator.open(Store.load(NAME).coordinator)
  end)

  after_each(function()
    MessageHandler.send_message = original.send
    MessageQueue.enqueue_notice = original.notice
    Notifier.retry_delivery = original.retry
    vim.ui.input = original.input
    vim.cmd("silent! only")
    vim.api.nvim_create_augroup("VibingProjectSupervisor", { clear = true })
    ChatBuffers.reset()
    vim.cmd.cd(original.cwd)
  end)

  it("opens a coordinator draft that names its role, beside an overview that follows the tasks", function()
    local draft = require("vibing.presentation.chat.view").get_chat_buffer(coordinator):extract_user_message()
    assert.is_truthy(draft:find("You coordinate the vibing.nvim project `auth`", 1, true))
    assert.is_truthy(draft:find("Move sessions to Redis", 1, true))

    local overview = vim.iter(vim.api.nvim_list_wins()):map(vim.api.nvim_win_get_buf):find(function(bufnr)
      return vim.api.nvim_buf_get_name(bufnr):find("vibing-project://auth", 1, true) ~= nil
    end)
    plan({ task("store") })
    wait_until(function()
      return table
        .concat(vim.api.nvim_buf_get_lines(overview, 0, -1, false), "\n")
        :find("- store: Title of store", 1, true) ~= nil
    end, "the overview to show the task")
  end)

  it("starts a worker in its own worktree with a brief that stands alone", function()
    vim.fn.writefile({ "Use tabs." }, Store.paths(NAME).instructions)
    plan({ task("store") })
    wait_for_workers(1)

    local brief = sent[1].message
    for _, expected in ipairs({ "Move sessions to Redis", "Use tabs.", "Brief of store", "nvim_project_report" }) do
      assert.is_truthy(brief:find(expected, 1, true), expected)
    end
    assert.is_nil(sent[1].from_bufnr)

    local name, task_id, chat = Supervisor.membership(sent[1].bufnr)
    assert.same({ NAME, "store" }, { name, task_id })
    assert.equals(".vibing/worktrees/auth/store", chat:parse_frontmatter().working_dir)
    assert.equals(1, vim.fn.filereadable(root .. "/.vibing/worktrees/auth/store/file.txt"))
    assert.equals("running", stored("store").status)
  end)

  it("starts the next task after a report, carrying the result over, without waking the coordinator", function()
    plan({ task("store"), task("api", { workspace = "store", depends_on = { "store" } }) })
    wait_for_workers(1)
    report(sent[1], "done")
    finish_turn(sent[1])
    wait_for_workers(2)

    assert.is_truthy(sent[2].message:find("Summary: done", 1, true))
    assert.equals(1, #notices)
    assert.is_true(notices[1].passive)

    report(sent[2], "done")
    assert.is_false(notices[2].passive)
  end)

  it("wakes the coordinator for a blocked task while other work runs, and holds its dependents", function()
    plan({ task("store"), task("api", { workspace = "store", depends_on = { "store" } }), task("docs") })
    wait_for_workers(2)
    local store = vim.iter(sent):find(function(worker)
      return select(2, Supervisor.membership(worker.bufnr)) == "store"
    end)
    report(store, "blocked")
    finish_turn(store)

    assert.equals("running", stored("docs").status)
    assert.is_false(notices[1].passive)
    assert.equals("pending", stored("api").status)
    assert.equals(2, #sent)
  end)

  it("tells the coordinator once when a worker stops without a report", function()
    plan({ task("store") })
    wait_for_workers(1)
    finish_turn(sent[1])
    finish_turn(sent[1])

    assert.equals(1, #notices)
    assert.is_truthy(notices[1].body:find("without calling nvim_project_report", 1, true))
    assert.is_true(stored("store").stalled)
  end)

  it("fails the task and wakes the coordinator when the worktree cannot be made", function()
    plan({ task("store", { base = "no-such-revision" }) })
    wait_until(function()
      return stored("store").status == "failed"
    end, "the failure")
    assert.is_truthy(stored("store").summary:find("git worktree add failed", 1, true))
    assert.is_false(notices[1].passive)
  end)

  it("starts nothing while paused and continues on resume", function()
    Service.set_state(NAME, "paused")
    plan({ task("store") })
    vim.wait(100)
    assert.equals("pending", stored("store").status)

    Service.set_state(NAME, "active")
    wait_for_workers(1)
  end)

  it("puts the worktree of a nested repository under the outer root", function()
    init_repo(root .. "/repos/web")
    plan({ task("web", { repo = "repos/web" }) })
    wait_for_workers(1)
    local worktree = root .. "/.vibing/worktrees/auth/web"
    assert.equals(1, vim.fn.filereadable(worktree .. "/file.txt"))
    assert.equals(vim.fn.resolve(worktree), vim.fn.resolve(Git.get_root(worktree)))
  end)

  it("lets only the coordinator plan and only a worker report", function()
    plan({ task("store") })
    wait_for_workers(1)
    assert.has_error(function()
      Handler.project_plan({ from_bufnr = sent[1].bufnr, tasks = { task("extra") } })
    end)
    assert.has_error(function()
      Handler.project_report({ from_bufnr = coordinator, status = "done", summary = "x" })
    end)
    assert.is_nil(stored("extra"))
  end)

  it("refuses a report for a cancelled task", function()
    plan({ task("store") })
    wait_for_workers(1)
    plan({}, { "store" })
    assert.has_error(function()
      report(sent[1], "done")
    end)
    assert.equals("cancelled", stored("store").status)
  end)

  it("requeues a start that a closed Neovim interrupted", function()
    Service.set_state(NAME, "paused")
    plan({ task("store") })
    Store.update(NAME, function(project)
      project.tasks[1].status = "running"
    end)
    Service.set_state(NAME, "active")
    wait_for_workers(1)
  end)

  it("follows a chat rename in the coordinator and the task records", function()
    plan({ task("store") })
    wait_for_workers(1)
    local from = vim.api.nvim_buf_get_name(sent[1].bufnr)
    local to = vim.fn.fnamemodify(from, ":h") .. "/renamed.md"
    vim.fn.rename(from, to)
    vim.fn.mkdir(Store.dir("unreadable"), "p") -- mkdir-ok: below tempname()
    vim.fn.writefile({ "{" }, Store.dir("unreadable") .. "/project.json")
    local chats = vim.fn.fnamemodify(from, ":h") .. "/"
    RenameSync.apply(from, to, chats, chats)
    assert.equals(Git.to_display_path(to), stored("store").chat)
    assert.is_nil(Store.load(NAME).coordinator:find("renamed", 1, true))
  end)
end)
