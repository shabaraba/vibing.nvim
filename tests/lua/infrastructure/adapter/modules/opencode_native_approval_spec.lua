local MODULE = "vibing.infrastructure.adapter.modules.opencode_native_approval"
local PROCESS = "vibing.infrastructure.adapter.modules.duplex_process"

describe("opencode_native_approval", function()
  local Approval, written

  local function load(sent)
    written = {}
    package.loaded[PROCESS] = {
      write = function(record, payload)
        table.insert(written, { record = record, payload = payload })
        return sent
      end,
    }
    package.loaded[MODULE] = nil
    Approval = require(MODULE)
  end

  before_each(function()
    load(true)
  end)

  after_each(function()
    package.loaded[MODULE] = nil
    package.loaded[PROCESS] = nil
  end)

  local function record(bridge)
    return { job_id = 11, process_id = "p1", _rpc = { hook_installed = bridge ~= false } }
  end

  local ALLOW_ONCE = { optionId = "allow_once", name = "Allow once", kind = "allow_once" }
  local REJECT_ONCE = { optionId = "reject_once", name = "Reject", kind = "reject_once" }
  local ALLOW_ALWAYS = { optionId = "allow_always", name = "Always allow", kind = "allow_always" }

  local function request(options)
    return {
      jsonrpc = "2.0",
      id = 7,
      method = "session/request_permission",
      params = {
        sessionId = "s-1",
        toolCall = {
          toolCallId = "call-1",
          kind = "execute",
          title = "Shell: echo hi",
        },
        options = options,
      },
    }
  end

  it("handles OpenCode's permission request and nothing else", function()
    assert.is_true(Approval.handles("session/request_permission"))
    assert.is_false(Approval.handles("session/update"))
    assert.is_false(Approval.handles(nil))
  end)

  it("selects the single-use option when the bridge is installed", function()
    local answered, notice = Approval.handle(record(), request({ ALLOW_ONCE, REJECT_ONCE, ALLOW_ALWAYS }))

    assert.is_true(answered)
    assert.same({
      { jsonrpc = "2.0", id = 7, result = { outcome = { outcome = "selected", optionId = "allow_once" } } },
    }, vim.tbl_map(function(call)
      return call.payload
    end, written))
    assert.is_nil(notice)
  end)

  it("refuses rather than approving when no bridge is installed", function()
    local answered, notice = Approval.handle(record(false), request({ ALLOW_ONCE, REJECT_ONCE }))

    assert.is_true(answered)
    assert.same(
      { jsonrpc = "2.0", id = 7, result = { outcome = { outcome = "selected", optionId = "reject_once" } } },
      written[1].payload
    )
    assert.is_truthy(notice)
    assert.is_truthy(notice:find("no vibing.nvim permission bridge", 1, true))
  end)

  it("answers on the process that asked", function()
    local asking = record()
    Approval.handle(asking, request({ ALLOW_ONCE }))
    assert.equals(asking, written[1].record)
  end)

  it("refuses out loud when no single-use approval is on offer", function()
    local answered, notice = Approval.handle(record(), request({ ALLOW_ALWAYS, REJECT_ONCE }))

    assert.is_true(answered)
    assert.same(
      { jsonrpc = "2.0", id = 7, result = { outcome = { outcome = "selected", optionId = "reject_once" } } },
      written[1].payload
    )
    assert.is_truthy(notice)
    assert.is_truthy(notice:find("Shell: echo hi", 1, true))
  end)

  it("cancels when OpenCode offered no options", function()
    local answered, notice = Approval.handle(record(), request({}))

    assert.is_true(answered)
    assert.same({ jsonrpc = "2.0", id = 7, result = { outcome = { outcome = "cancelled" } } }, written[1].payload)
    assert.is_truthy(notice)
  end)

  describe("when the write fails", function()
    it("reports the single-use answer as unanswered", function()
      load(false)
      local answered, notice = Approval.handle(record(), request({ ALLOW_ONCE }))

      assert.is_false(answered)
      assert.is_nil(notice)
    end)

    it("reports a refusal as unanswered, and says nothing about it", function()
      load(false)
      local answered, notice = Approval.handle(record(), request({ REJECT_ONCE }))

      assert.is_false(answered)
      assert.is_nil(notice)
    end)
  end)
end)
