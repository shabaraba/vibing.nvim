local ChatBuffer = require("vibing.presentation.chat.buffer")

describe("ChatBuffer:send_message with unreadable frontmatter", function()
  local chat
  local messages
  local original_notify

  ---@param first_line string
  ---@return string[]
  local function open_chat(first_line)
    local lines = {
      first_line,
      "vibing.nvim: true",
      "permission_mode: auto",
      "permissions_allow:",
      "  - Edit",
      "---",
      "",
      "## User <!-- unsent -->",
      "",
      "fix the button",
    }
    chat = ChatBuffer:new({})
    chat.buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(chat.buf, 0, -1, false, lines)
    return lines
  end

  before_each(function()
    messages = {}
    original_notify = vim.notify
    vim.notify = function(msg, level)
      table.insert(messages, { msg = msg, level = level })
    end
  end)

  after_each(function()
    vim.notify = original_notify
    if chat and chat.buf and vim.api.nvim_buf_is_valid(chat.buf) then
      vim.api.nvim_buf_delete(chat.buf, { force = true })
    end
  end)

  ---@return boolean
  local function reported_unreadable_frontmatter()
    for _, entry in ipairs(messages) do
      if entry.msg:find("frontmatter cannot be read", 1, true) then
        return true
      end
    end
    return false
  end

  it("refuses to send and leaves the unsent message exactly as written", function()
    local lines = open_chat("--z  -")

    assert.is_false(chat:send_message())

    assert.is_true(reported_unreadable_frontmatter())
    assert.equals(vim.log.levels.ERROR, messages[1].level)
    assert.same(lines, vim.api.nvim_buf_get_lines(chat.buf, 0, -1, false))
    assert.is_false(chat._is_sending)
  end)

  it("does not cancel a request that is already running", function()
    open_chat("--z  -")
    local cancelled = false
    chat.cancel_request = function()
      cancelled = true
    end

    chat:send_message()

    assert.is_false(cancelled)
  end)

  it("does not refuse a chat whose frontmatter is intact", function()
    open_chat("---")
    chat.cancel_request = function() end
    chat._try_schedule_instead_of_send = function()
      return true
    end

    assert.is_true(chat:send_message())
    assert.is_false(reported_unreadable_frontmatter())
  end)

  it("still adopts a turn the CLI started by itself", function()
    open_chat("--z  -")
    chat.cancel_request = function() end
    chat._try_schedule_instead_of_send = function()
      return true
    end

    chat:send_message({ adopt_cli_turn = true })

    assert.is_false(reported_unreadable_frontmatter())
  end)
end)
