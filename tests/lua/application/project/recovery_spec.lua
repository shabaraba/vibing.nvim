vim.opt.runtimepath:prepend(vim.fn.getcwd())

local ContinuationChat = require("vibing.application.chat.use_cases.continuation_chat")
local Git = require("vibing.core.utils.git")
local Harness = require("tests.helpers.project_harness")
local Notifier = require("vibing.application.chat.completion_notifier")
local Service = require("vibing.application.project.service")
local Store = require("vibing.infrastructure.storage.project_store")
local Supervisor = require("vibing.application.project.supervisor")

local NAME = Harness.NAME
local task, plan, stored = Harness.task, Harness.plan, Harness.stored
local report, finish_turn = Harness.report, Harness.finish_turn
local wait_until, wait_for_workers = Harness.wait_until, Harness.wait_for_workers

describe("project harness recovery", function()
  before_each(Harness.setup)
  after_each(Harness.teardown)

  local function set_responding(worker, responding)
    Harness.chat_of(worker).is_responding = function()
      return responding
    end
  end

  it("holds the worktree of a worker that reported until its turn ends", function()
    plan({ task("store"), task("api", { workspace = "store", depends_on = { "store" } }), task("docs") })
    wait_for_workers(2)
    local store = Harness.worker_of("store")
    set_responding(store, true)
    report(store, "done")
    finish_turn(Harness.worker_of("docs"))
    assert.equals("pending", stored("api").status)

    set_responding(store, false)
    finish_turn(store)
    wait_for_workers(3)
  end)

  it("tells the coordinator about workers lost with a closed Neovim, once", function()
    plan({ task("store"), task("docs") })
    wait_for_workers(2)
    vim.api.nvim_buf_delete(Harness.worker_of("store").bufnr, { force = true })
    set_responding(Harness.worker_of("docs"), true)

    vim.cmd.VibingProject(NAME)
    vim.cmd.VibingProject(NAME)
    assert.equals(1, #Harness.notices)
    assert.is_truthy(Harness.notices[1].body:find("`store`", 1, true))
    assert.is_nil(Harness.notices[1].body:find("`docs`", 1, true))
  end)

  it("reports a blocked worker that stops again after being sent back, but not its reporting turn", function()
    plan({ task("store") })
    wait_for_workers(1)
    local store = Harness.sent[1]
    report(store, "blocked")
    finish_turn(store)
    assert.equals(1, #Harness.notices)
    finish_turn(store)
    assert.equals(2, #Harness.notices)
  end)

  it("clears the stalled mark once the worker is working again", function()
    plan({ task("store") })
    wait_for_workers(1)
    finish_turn(Harness.sent[1])
    assert.is_true(stored("store").stalled)
    set_responding(Harness.sent[1], true)
    finish_turn({ bufnr = Harness.coordinator })
    assert.is_nil(stored("store").stalled)
  end)

  it("leaves a stop to the notifier only while the notifier will deliver it", function()
    plan({ task("store") })
    wait_for_workers(1)
    local store = Harness.sent[1]
    Harness.chat_of(store).get_stop_reason = function()
      return "error"
    end
    Notifier.subscribe(Harness.coordinator, store.bufnr, "Request")
    finish_turn(store)
    assert.equals(0, #Harness.notices)

    Notifier.forget(store.bufnr)
    finish_turn(store)
    assert.equals(1, #Harness.notices)
  end)

  it("registers the supervisor ahead of the notifier, which uses the subscription up", function()
    local source = table.concat(vim.fn.readfile(vim.api.nvim_get_runtime_file("lua/vibing/init.lua", false)[1]), "\n")
    local supervisor = source:find('project.supervisor").setup()', 1, true)
    local notifier = source:find('chat.completion_notifier").setup()', 1, true)
    assert.is_true(supervisor < notifier)
  end)

  it("keeps working after the user moves to another repository", function()
    plan({ task("store"), task("api", { workspace = "store", depends_on = { "store" } }) })
    wait_for_workers(1)
    local elsewhere = vim.fn.tempname()
    Harness.init_repo(elsewhere)
    vim.cmd.cd(elsewhere)
    local moved_to = vim.fn.getcwd()

    report(Harness.sent[1], "done")
    finish_turn(Harness.sent[1])
    wait_for_workers(2)
    assert.equals(moved_to, vim.fn.getcwd())
    assert.equals(0, vim.fn.isdirectory(elsewhere .. "/.vibing"))

    assert.equals(".vibing/worktrees/auth/store", Harness.chat_of(Harness.sent[2]):parse_frontmatter().working_dir)
    vim.cmd.cd(Harness.root)
    assert.equals("running", stored("api").status)
  end)

  it("sees directories of one repository as one repository", function()
    vim.fn.mkdir(Harness.root .. "/packages/api", "p") -- mkdir-ok: below tempname()
    vim.fn.mkdir(Harness.root .. "/packages/web", "p") -- mkdir-ok: below tempname()
    local api = task("api", { repo = "packages/api" })
    assert.has_error(function()
      plan({ api, task("web", { repo = "packages/web", depends_on = { "api" } }) })
    end)
    Service.set_state(NAME, "paused")
    plan({ api, task("web", { repo = "packages/web", workspace = "api", depends_on = { "api" } }) })
    assert.equals("api", stored("web").workspace)
  end)

  it("fails a task whose base its existing workspace does not contain", function()
    plan({ task("store") })
    wait_for_workers(1)
    Harness.git(Harness.root, "checkout", "-q", "-b", "ahead")
    vim.fn.writefile({ "more" }, Harness.root .. "/more.txt")
    Harness.git(Harness.root, "add", "more.txt")
    Harness.git(Harness.root, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "more")
    plan({ task("api", { workspace = "store", base = "ahead" }) })
    report(Harness.sent[1], "done")
    finish_turn(Harness.sent[1])
    wait_until(function()
      return stored("api").status == "failed"
    end, "the failure")
    assert.is_truthy(stored("api").summary:find("does not contain base 'ahead'", 1, true))
  end)

  it("starts beside a branch named like the project", function()
    Harness.git(Harness.root, "branch", NAME)
    plan({ task("store") })
    wait_for_workers(1)
  end)

  it("fails every task when the worktree directory cannot be made", function()
    vim.fn.writefile({}, Harness.root .. "/.vibing/worktrees")
    plan({ task("store"), task("docs") })
    wait_until(function()
      return stored("store").status == "failed" and stored("docs").status == "failed"
    end, "both failures")
  end)

  it("waits for a worktree that is still being created for a cancelled task", function()
    local system, pending = vim.system, nil
    vim.system = function(command, opts, on_exit)
      if command[2] == "worktree" and not pending then
        pending = function()
          system(command, opts, on_exit)
        end
        vim.fn.mkdir(Harness.root .. "/.vibing/worktrees/auth/store", "p") -- mkdir-ok: below tempname()
        return
      end
      return system(command, opts, on_exit)
    end
    plan({ task("store") })
    local held = vim.wait(1000, function()
      return pending ~= nil
    end, 10)
    plan({ task("again", { workspace = "store" }) }, { "store" })
    vim.wait(100)
    vim.system = system
    assert.is_true(held)
    assert.equals(0, #Harness.sent)
    pending()
    wait_for_workers(1)
    assert.equals("again", select(2, Supervisor.membership(Harness.sent[1].bufnr)))
  end)

  it("opens again from another tab while the overview is shown", function()
    vim.cmd.tabnew()
    vim.cmd.VibingProject(NAME)
    local shown = vim.iter(vim.api.nvim_tabpage_list_wins(0)):any(function(win)
      return vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)):find("vibing-project://auth", 1, true) ~= nil
    end)
    assert.is_true(shown)
  end)

  it("makes a new coordinator when the recorded chat file is gone", function()
    local old = Store.load(NAME).coordinator
    vim.wait(20)
    vim.api.nvim_buf_delete(Harness.coordinator, { force = true })
    assert.equals(0, vim.fn.delete(Git.from_display_path(old)))
    vim.cmd.VibingProject(NAME)
    local current = Store.load(NAME).coordinator
    assert.are_not.equal(old, current)
    assert.equals(1, vim.fn.filereadable(Git.from_display_path(current)))
  end)

  it("hands a role in the project over to the chat that continues it", function()
    plan({ task("store") })
    wait_for_workers(1)
    for _, source in ipairs({ Harness.chat_of({ bufnr = Harness.coordinator }), Harness.chat_of(Harness.sent[1]) }) do
      local session = assert(ContinuationChat.create(source, { body = "go on", suffix = "continued" }))
      assert.equals(NAME, session.frontmatter.project)
      local path = Git.to_display_path(session.file_path)
      local task_id = session.frontmatter.project_task
      assert.equals(path, task_id and stored(task_id).chat or Store.load(NAME).coordinator)
    end
  end)

  it("shows the coordinator even when new chats open without a window", function()
    local window = require("vibing").get_config().ui.window
    local position = window.position
    window.position = "back"
    vim.cmd.enew()
    local ok, err = pcall(vim.cmd.VibingProject, "second")
    window.position = position
    assert.is_true(ok, err)
    local second = vim.fn.fnamemodify(Store.load("second").coordinator, ":t")
    assert.equals(second, vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"))
  end)
end)
