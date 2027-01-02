local OverviewLines = require("vibing.presentation.project.overview_lines")

describe("project overview lines", function()
  local function render(tasks, statuses)
    for _, task in ipairs(tasks) do
      task.title = task.title or "Title"
      task.depends_on = task.depends_on or {}
    end
    local project = { name = "auth", goal = "First\nsecond", state = "active", tasks = tasks }
    return OverviewLines.render(project, function(chat)
      return (statuses or {})[chat]
    end)
  end

  local function group_of(lines, id)
    local group
    for _, line in ipairs(lines) do
      group = line:match("^## (.-) %(") or group
      if line:find("- " .. id .. ":", 1, true) then
        return group
      end
    end
  end

  it("puts whatever needs the user under Waiting on you", function()
    local lines = render({
      { id = "approval", status = "running", chat = "a" },
      { id = "silent", status = "running", chat = "b", stalled = true },
      { id = "closed", status = "running", chat = "c" },
      { id = "blocked", status = "blocked", chat = "d" },
      { id = "busy", status = "running", chat = "e" },
      { id = "retrying", status = "failed", chat = "e" },
    }, { a = "waiting_approval", b = "idle", d = "idle", e = "responding" })
    for _, id in ipairs({ "approval", "silent", "closed", "blocked" }) do
      assert.equals("Waiting on you", group_of(lines, id), id)
    end
    assert.equals("Working", group_of(lines, "busy"))
    assert.equals("Working", group_of(lines, "retrying"))
  end)

  it("maps a task line to its chat and keeps every line single", function()
    local lines, chats = render({ { id = "store", status = "done", chat = "worker.md" } })
    local row = vim.iter(ipairs(lines)):find(function(_, line)
      return line:find("- store:", 1, true) ~= nil
    end)
    assert.equals("worker.md", chats[row])
    for _, line in ipairs(lines) do
      assert.is_nil(line:find("\n", 1, true))
    end
  end)
end)
