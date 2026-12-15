---@diagnostic disable: undefined-field
local Guard = require("vibing.infrastructure.adapter.modules.pi_loop_guard")

local function call(name, args)
  return { type = "tool_execution_start", toolName = name, args = args or {} }
end

local function assistant(blocks)
  return { type = "message_end", message = { role = "assistant", content = blocks } }
end

local function feed(guard, msg, times)
  local reason
  for _ = 1, times do
    reason = Guard.observe(guard, msg)
  end
  return reason
end

describe("Pi loop guard", function()
  describe("identical tool calls", function()
    it("stays quiet below the limit", function()
      local guard = Guard.new()
      assert.is_nil(feed(guard, call("bash", { command = "ls" }), Guard.MAX_IDENTICAL_TOOL_CALLS - 1))
    end)

    it("trips at the limit and names the tool and the count", function()
      local guard = Guard.new()
      local reason = feed(guard, call("bash", { command = "rm -f /tmp/x" }), Guard.MAX_IDENTICAL_TOOL_CALLS)
      assert.is_truthy(reason:find("bash", 1, true))
      assert.is_truthy(reason:find(tostring(Guard.MAX_IDENTICAL_TOOL_CALLS), 1, true))
    end)

    it("starts counting again when a different call intervenes", function()
      local guard = Guard.new()
      feed(guard, call("bash", { command = "a" }), Guard.MAX_IDENTICAL_TOOL_CALLS - 1)
      Guard.observe(guard, call("bash", { command = "b" }))
      assert.is_nil(feed(guard, call("bash", { command = "a" }), Guard.MAX_IDENTICAL_TOOL_CALLS - 1))
    end)

    it("tells calls apart by their arguments, not only their name", function()
      local guard = Guard.new()
      for index = 1, Guard.MAX_IDENTICAL_TOOL_CALLS * 2 do
        assert.is_nil(Guard.observe(guard, call("bash", { command = "step " .. index })))
      end
    end)

    it("treats argument tables with the same content as identical whatever their key order", function()
      local guard = Guard.new()
      local reason
      for index = 1, Guard.MAX_IDENTICAL_TOOL_CALLS do
        local args = index % 2 == 0 and { a = 1, b = 2 } or { b = 2, a = 1 }
        reason = Guard.observe(guard, call("read", args))
      end
      assert.is_truthy(reason)
    end)
  end)

  describe("blank assistant messages", function()
    local blank = assistant({
      { type = "thinking", thinking = '" "' },
      { type = "text", text = '" "\n\n" "' },
    })

    it("stays quiet for one blank message", function()
      assert.is_nil(Guard.observe(Guard.new(), blank))
    end)

    it("trips on consecutive blank messages", function()
      local guard = Guard.new()
      local reason = feed(guard, blank, Guard.MAX_EMPTY_MESSAGES)
      assert.is_truthy(reason:find("blank", 1, true))
    end)

    it("is reset by a message that says something", function()
      local guard = Guard.new()
      Guard.observe(guard, blank)
      Guard.observe(guard, assistant({ { type = "text", text = "Done." } }))
      assert.is_nil(Guard.observe(guard, blank))
    end)

    it("does not count a message with real thinking, even when its text is blank", function()
      local guard = Guard.new()
      local thoughtful = assistant({
        { type = "thinking", thinking = "Checking the build output." },
        { type = "text", text = " " },
      })
      assert.is_nil(feed(guard, thoughtful, Guard.MAX_EMPTY_MESSAGES + 1))
    end)

    it("does not count a message that calls a tool, even when its thinking is blank", function()
      local guard = Guard.new()
      local calling = assistant({
        { type = "thinking", thinking = " " },
        { type = "toolCall", name = "bash", arguments = { command = "ls" } },
      })
      assert.is_nil(feed(guard, calling, Guard.MAX_EMPTY_MESSAGES + 1))
    end)

    it("does not count a message without any thinking block", function()
      local guard = Guard.new()
      assert.is_nil(feed(guard, assistant({ { type = "text", text = " " } }), Guard.MAX_EMPTY_MESSAGES + 1))
    end)

    it("ignores messages that are not from the assistant", function()
      local guard = Guard.new()
      local user = { type = "message_end", message = { role = "user", content = {} } }
      assert.is_nil(feed(guard, user, Guard.MAX_EMPTY_MESSAGES + 1))
    end)
  end)

  it("ignores events it has no opinion about", function()
    assert.is_nil(Guard.observe(Guard.new(), { type = "turn_start" }))
  end)
end)
