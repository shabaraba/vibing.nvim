describe("recall handler", function()
  local handler
  local original_notify

  before_each(function()
    original_notify = package.loaded["vibing.core.utils.notify"]
    package.loaded["vibing.application.chat.handlers.recall"] = nil
    package.loaded["vibing.application.chat.handlers.new_session"] = nil
    handler = require("vibing.application.chat.handlers.recall")
  end)

  after_each(function()
    package.loaded["vibing.application.chat.handlers.recall"] = nil
    package.loaded["vibing.application.chat.handlers.new_session"] = nil
    package.loaded["vibing.core.utils.notify"] = original_notify
  end)

  it("drops the session id and hands back a message that asks for the buffer to be re-read", function()
    local written = {}
    local chat_buffer = {
      session_id = "old-session",
      update_frontmatter = function(_, key, value)
        written[key] = value
        return true
      end,
    }

    local handled, expanded = handler({}, chat_buffer)

    assert.is_true(handled)
    assert.is_nil(chat_buffer.session_id)
    assert.equals("~", written.session_id)
    assert.is_nil(written.agent)
    assert.is_nil(written.model)
    assert.matches("Re%-read this chat's own buffer", expanded)
    assert.matches("resume the work in progress", expanded)
    assert.matches("outward%-facing", expanded)
    assert.matches("check whether it took effect", expanded)
    assert.is_nil(expanded:match("acknowledgment only"))
  end)

  it("is delivered to the send path by commands.execute", function()
    local Commands = require("vibing.application.chat.commands")
    Commands.register({ name = "recall", handler = handler, description = "recall" })
    local chat_buffer = {
      session_id = "old-session",
      update_frontmatter = function()
        return true
      end,
    }

    local handled, expanded = Commands.execute("/recall", chat_buffer)

    assert.is_true(handled)
    assert.is_string(expanded)
    assert.is_nil(chat_buffer.session_id)
  end)
end)
