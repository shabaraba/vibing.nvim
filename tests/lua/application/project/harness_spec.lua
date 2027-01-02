vim.opt.runtimepath:prepend(vim.fn.getcwd())

local Git = require("vibing.core.utils.git")
local Handler = require("vibing.infrastructure.rpc.handlers.project")
local Harness = require("tests.helpers.project_harness")
local RenameSync = require("vibing.application.link.rename_sync")
local Service = require("vibing.application.project.service")
local Store = require("vibing.infrastructure.storage.project_store")
local Supervisor = require("vibing.application.project.supervisor")

local NAME = Harness.NAME
local task, plan, stored = Harness.task, Harness.plan, Harness.stored
local report, finish_turn = Harness.report, Harness.finish_turn
local wait_until, wait_for_workers = Harness.wait_until, Harness.wait_for_workers

describe("project harness", function()
  before_each(Harness.setup)
  after_each(Harness.teardown)

  it("opens a coordinator draft that names its role, beside an overview that follows the tasks", function()
    local draft = require("vibing.presentation.chat.view").get_chat_buffer(Harness.coordinator):extract_user_message()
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

    local brief = Harness.sent[1].message
    for _, expected in ipairs({ "Move sessions to Redis", "Use tabs.", "Brief of store", "nvim_project_report" }) do
      assert.is_truthy(brief:find(expected, 1, true), expected)
    end
    assert.is_nil(Harness.sent[1].from_bufnr)

    local name, task_id, chat = Supervisor.membership(Harness.sent[1].bufnr)
    assert.same({ NAME, "store" }, { name, task_id })
    assert.equals(".vibing/worktrees/auth/store", chat:parse_frontmatter().working_dir)
    assert.equals(1, vim.fn.filereadable(Harness.root .. "/.vibing/worktrees/auth/store/file.txt"))
    assert.equals("running", stored("store").status)
  end)

  it("starts the next task after a report, carrying the result over, without waking the coordinator", function()
    plan({ task("store"), task("api", { workspace = "store", depends_on = { "store" } }) })
    wait_for_workers(1)
    report(Harness.sent[1], "done")
    finish_turn(Harness.sent[1])
    wait_for_workers(2)

    assert.is_truthy(Harness.sent[2].message:find("Summary: done", 1, true))
    assert.equals(1, #Harness.notices)
    assert.is_true(Harness.notices[1].passive)

    report(Harness.sent[2], "done")
    assert.is_false(Harness.notices[2].passive)
  end)

  it("wakes the coordinator for a blocked task while other work runs, and holds its dependents", function()
    plan({ task("store"), task("api", { workspace = "store", depends_on = { "store" } }), task("docs") })
    wait_for_workers(2)
    local store = Harness.worker_of("store")
    report(store, "blocked")
    finish_turn(store)

    assert.equals("running", stored("docs").status)
    assert.is_false(Harness.notices[1].passive)
    assert.equals("pending", stored("api").status)
    assert.equals(2, #Harness.sent)
  end)

  it("tells the coordinator every time a worker stops without a report", function()
    plan({ task("store") })
    wait_for_workers(1)
    finish_turn(Harness.sent[1])
    finish_turn(Harness.sent[1])

    assert.equals(2, #Harness.notices)
    assert.is_truthy(Harness.notices[1].body:find("without calling nvim_project_report", 1, true))
    assert.is_true(stored("store").stalled)
  end)

  it("fails the task and wakes the coordinator when the worktree cannot be made", function()
    plan({ task("store", { base = "no-such-revision" }) })
    wait_until(function()
      return stored("store").status == "failed"
    end, "the failure")
    assert.is_truthy(stored("store").summary:find("git worktree add failed", 1, true))
    assert.is_false(Harness.notices[1].passive)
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
    Harness.init_repo(Harness.root .. "/repos/web")
    plan({ task("web", { repo = "repos/web" }) })
    wait_for_workers(1)
    local worktree = Harness.root .. "/.vibing/worktrees/auth/web"
    assert.equals(1, vim.fn.filereadable(worktree .. "/file.txt"))
    assert.equals(vim.fn.resolve(worktree), vim.fn.resolve(Git.get_root(worktree)))
  end)

  it("lets only the coordinator plan and only a worker report", function()
    plan({ task("store") })
    wait_for_workers(1)
    assert.has_error(function()
      Handler.project_plan({ from_bufnr = Harness.sent[1].bufnr, tasks = { task("extra") } })
    end)
    assert.has_error(function()
      Handler.project_report({ from_bufnr = Harness.coordinator, status = "done", summary = "x" })
    end)
    assert.is_nil(stored("extra"))
  end)

  it("refuses a report for a cancelled task", function()
    plan({ task("store") })
    wait_for_workers(1)
    plan({}, { "store" })
    assert.has_error(function()
      report(Harness.sent[1], "done")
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

  it("follows a chat rename in the task records, past a project it cannot read", function()
    plan({ task("store") })
    wait_for_workers(1)
    local from = vim.api.nvim_buf_get_name(Harness.sent[1].bufnr)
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
