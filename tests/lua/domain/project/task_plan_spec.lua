local Schedule = require("vibing.domain.project.schedule")
local TaskPlan = require("vibing.domain.project.task_plan")

local function task(id, fields)
  return vim.tbl_extend("force", { id = id, title = "Title of " .. id, brief = "Do " .. id }, fields or {})
end

local function ids(tasks)
  return vim.tbl_map(function(entry)
    return entry.id
  end, tasks)
end

local function with_status(tasks, statuses)
  for _, entry in ipairs(tasks) do
    entry.status = statuses[entry.id] or entry.status
  end
  return tasks
end

describe("TaskPlan.extend", function()
  local function rejects(pattern, additions, existing)
    local ok, err = pcall(TaskPlan.extend, existing or {}, additions)
    assert.is_false(ok)
    assert.is_truthy(tostring(err):match(pattern), tostring(err))
  end

  it("fills defaults and drops JSON nulls", function()
    local added = TaskPlan.extend({}, { task("api", { base = vim.NIL, model = vim.NIL, depends_on = vim.NIL }) })[1]
    assert.equals("pending", added.status)
    assert.equals("api", added.workspace)
    assert.equals(".", added.repo)
    assert.same({}, added.depends_on)
    assert.is_nil(added.base)
    assert.is_nil(added.model)
  end)

  it("leaves the existing tasks untouched when an addition is refused", function()
    local existing = TaskPlan.extend({}, { task("api") })
    rejects("already exists", { task("ui"), task("api") }, existing)
    assert.same({ "api" }, ids(existing))
  end)

  it("refuses ids that frontmatter would read back as another type", function()
    rejects("start with a letter", { task("1") })
    rejects("start with a letter", { task("../up") })
  end)

  it("refuses unknown, cyclic and cancelled dependencies", function()
    rejects("unknown task 'ghost'", { task("api", { depends_on = { "ghost" } }) })
    rejects("cycle", {
      task("a", { workspace = "w", depends_on = { "b" } }),
      task("b", { workspace = "w", depends_on = { "a" } }),
    })
    local existing = with_status(TaskPlan.extend({}, { task("api") }), { api = "cancelled" })
    rejects("depends on cancelled", { task("ui", { workspace = "api", depends_on = { "api" } }) }, existing)
  end)

  it("refuses a dependency whose changes the task could not see", function()
    rejects("would not see the changes", { task("api"), task("ui", { depends_on = { "api" } }) })
  end)

  it("accepts the dependencies whose changes are visible or irrelevant", function()
    local tasks = TaskPlan.extend({}, {
      task("research", { read_only = true }),
      task("api", { depends_on = { "research" } }),
      task("same-tree", { workspace = "api", depends_on = { "api" } }),
      task("based", { base = "main", depends_on = { "api" } }),
      task("other-repo", { repo = "repos/web", depends_on = { "api" } }),
    })
    assert.equals(5, #tasks)
  end)

  it("refuses a workspace spanning repositories, read_only with a workspace, and an option as base", function()
    rejects("cannot span", { task("a", { workspace = "w" }), task("b", { workspace = "w", repo = "repos/web" }) })
    rejects("read_only", { task("a", { read_only = true, workspace = "w" }) })
    rejects("git revision", { task("a", { base = "--force" }) })
    rejects("read_only", { task("a", { read_only = true, base = "main" }) })
  end)

  it("gives workspaces that differ only in case one name", function()
    local tasks = TaskPlan.extend({}, { task("API"), task("api") })
    assert.same({ "api", "api" }, { tasks[1].workspace, tasks[2].workspace })
  end)
end)

describe("Schedule.startable", function()
  it("serializes a workspace and runs separate ones together", function()
    local tasks = TaskPlan.extend({}, { task("a", { workspace = "w" }), task("b", { workspace = "w" }), task("c") })
    assert.same({ "a", "c" }, ids(Schedule.startable(tasks, 3)))
  end)

  it("keeps a workspace held while its task is running, blocked or failed", function()
    for _, status in ipairs({ "running", "blocked", "failed" }) do
      local tasks = TaskPlan.extend({}, { task("a", { workspace = "w" }), task("b", { workspace = "w" }) })
      assert.same({}, Schedule.startable(with_status(tasks, { a = status }), 3), status)
    end
  end)

  it("counts running tasks against the limit", function()
    local tasks = with_status(TaskPlan.extend({}, { task("a"), task("b"), task("c") }), { a = "running" })
    assert.same({ "b" }, ids(Schedule.startable(tasks, 2)))
  end)

  it("waits for a dependency to be done", function()
    local tasks = TaskPlan.extend({}, { task("a"), task("b", { base = "main", depends_on = { "a" } }) })
    assert.same({ "a" }, ids(Schedule.startable(tasks, 3)))
    assert.same({ "b" }, ids(Schedule.startable(with_status(tasks, { a = "done" }), 3)))
  end)
end)

describe("Schedule.cancel", function()
  it("takes unfinished dependents along and leaves finished work", function()
    local tasks = with_status(
      TaskPlan.extend({}, {
        task("a", { workspace = "w" }),
        task("b", { workspace = "w", depends_on = { "a" } }),
        task("c", { workspace = "w", depends_on = { "b" } }),
        task("d"),
      }),
      { a = "done", b = "running" }
    )
    assert.same({ "b", "c" }, ids(Schedule.cancel(tasks, { "b" })))
    assert.equals("done", tasks[1].status)
    assert.equals("pending", tasks[4].status)
  end)

  it("keeps the dependents of a task that is already done", function()
    local tasks = TaskPlan.extend(
      {},
      { task("a", { workspace = "w" }), task("b", { workspace = "w", depends_on = { "a" } }) }
    )
    assert.same({}, Schedule.cancel(with_status(tasks, { a = "done" }), { "a" }))
    assert.equals("pending", tasks[2].status)
  end)
end)
