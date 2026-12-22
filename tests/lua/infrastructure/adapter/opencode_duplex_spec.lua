local helper = require("tests.helpers.adapter_stream")
local Adapter = require("vibing.infrastructure.adapter.opencode_cli")
local Pool = require("vibing.infrastructure.adapter.modules.duplex_pool")
local PluginDirs = require("vibing.infrastructure.plugins.plugin_dirs")
local SettingsGenerator = require("vibing.infrastructure.hooks.opencode_settings_generator")

describe("OpenCode duplex ACP", function()
  local jobs, adapter, root

  before_each(function()
    jobs = helper.stub_jobstart()
    helper.reset_path_caches()
    PluginDirs.clear_cache()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    vim.fn.exepath = function()
      return helper.fake_binary("duplex-opencode")
    end
    adapter = Adapter:new({
      ai = {
        chat = { agent = "opencode", model = "opencode/big-pickle" },
        agents = { opencode = { process = "duplex" } },
      },
      integrations = { plugins = { project_dir = false } },
    })
  end)

  after_each(function()
    Pool._reset()
    jobs.restore()
    PluginDirs.clear_cache()
    helper.reset_path_caches()
    vim.fn.delete(root, "rf")
  end)

  local function send(extra)
    local result = { responses = {} }
    result.turn, result.process = adapter:stream(
      "hello",
      vim.tbl_extend("force", { chat_bufnr = 7, cwd = root, permissions_allow = {} }, extra or {}),
      function() end,
      function(response)
        table.insert(result.responses, response)
      end
    )
    return result
  end

  local function frames(call)
    return jobs.sent(call)
  end

  local function last(call)
    return frames(call)[#frames(call)]
  end

  local function reply_to(call, id, result)
    jobs.emit(call, { vim.json.encode({ id = id, result = result }) })
  end

  local function reply(call, result)
    reply_to(call, last(call).id, result)
  end

  local function open_session(call)
    assert.equals("initialize", last(call).method)
    reply(call, { protocolVersion = 1 })
    assert.equals("session/new", last(call).method)
    local session_new = last(call)
    reply(call, {
      sessionId = "oc-session-1",
      configOptions = {
        { id = "model", currentValue = "opencode/big-pickle" },
        { id = "mode", currentValue = "build" },
        { id = "effort", currentValue = "default" },
      },
    })
    return session_new
  end

  local function end_turn(call)
    reply(call, { stopReason = "end_turn" })
  end

  it("offers the bundled server on session/new and names its tools in the instruction file", function()
    local result = send()
    local call = jobs.only_call()
    local session_new = open_session(call)

    assert.equals(root, session_new.params.cwd)
    local by_name = {}
    for _, server in ipairs(session_new.params.mcpServers) do
      by_name[server.name] = server
    end
    assert.is_not_nil(by_name["vibing-nvim"])

    local env_config = vim.json.decode(call.opts.env.OPENCODE_CONFIG_CONTENT)
    assert.is_true(vim.tbl_contains(env_config.plugins, SettingsGenerator.plugin_dir(root)))
    assert.is_truthy(#env_config.skills >= 1)
    assert.equals(1, #env_config.instructions)
    local text = table.concat(vim.fn.readfile(env_config.instructions[1]), "\n")
    assert.is_truthy(text:find("vibing-nvim_<tool>", 1, true))

    end_turn(call)
    assert.equals(1, #result.responses)
  end)

  it("carries the language instruction on the duplex prompt", function()
    local result = send({ language = "ja" })
    local call = jobs.only_call()
    open_session(call)
    local prompt = last(call)
    assert.equals("session/prompt", prompt.method)
    assert.is_truthy(prompt.params.prompt[1].text:find("Always respond in Japanese (ja).", 1, true))

    end_turn(call)
    assert.equals(1, #result.responses)
  end)

  it("answers session/request_permission with allow_once while the bridge is installed", function()
    local result = send()
    local call = jobs.only_call()
    open_session(call)
    assert.equals("session/prompt", last(call).method)
    local prompt_id = last(call).id

    jobs.emit(call, {
      vim.json.encode({
        jsonrpc = "2.0",
        id = 7,
        method = "session/request_permission",
        params = {
          sessionId = "oc-session-1",
          toolCall = { toolCallId = "call-1", kind = "execute", title = "Shell: echo hi" },
          options = {
            { optionId = "allow-once", kind = "allow_once" },
            { optionId = "allow-always", kind = "allow_always" },
            { optionId = "reject-once", kind = "reject_once" },
          },
        },
      }),
    })

    local answer = last(call)
    assert.equals(7, answer.id)
    assert.equals("selected", answer.result.outcome.outcome)
    assert.equals("allow-once", answer.result.outcome.optionId)

    reply_to(call, prompt_id, { stopReason = "end_turn" })
    assert.equals(1, #result.responses)
  end)

  it("refuses a permission request on a turn where the bridge was not installed", function()
    local first = send()
    local call = jobs.only_call()
    open_session(call)
    end_turn(call)
    assert.equals(1, #first.responses)

    local original_ensure = SettingsGenerator.ensure
    SettingsGenerator.ensure = function()
      error("bridge unavailable")
    end
    local second = send()
    SettingsGenerator.ensure = original_ensure

    assert.equals(first.process, second.process)
    assert.equals("session/prompt", last(call).method)
    local prompt_id = last(call).id
    jobs.emit(call, {
      vim.json.encode({
        jsonrpc = "2.0",
        id = 8,
        method = "session/request_permission",
        params = {
          sessionId = "oc-session-1",
          toolCall = { toolCallId = "call-2", kind = "write", title = "Write /tmp/x" },
          options = {
            { optionId = "allow-once", kind = "allow_once" },
            { optionId = "reject-once", kind = "reject_once" },
          },
        },
      }),
    })

    local answer = last(call)
    assert.equals(8, answer.id)
    assert.equals("reject-once", answer.result.outcome.optionId)

    reply_to(call, prompt_id, { stopReason = "end_turn" })
    assert.equals(1, #second.responses)
  end)
end)
