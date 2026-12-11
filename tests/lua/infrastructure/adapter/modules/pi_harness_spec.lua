---@diagnostic disable: undefined-field
local Builder = require("vibing.infrastructure.adapter.modules.pi_command_builder")
local PiVersion = require("vibing.infrastructure.adapter.modules.pi_version")
local PiMcpServers = require("vibing.infrastructure.adapter.modules.pi_mcp_servers")
local PiSystemPrompt = require("vibing.infrastructure.adapter.modules.pi_system_prompt")
local PiSkillArgs = require("vibing.infrastructure.adapter.modules.pi_skill_args")
local Vocabulary = require("vibing.infrastructure.adapter.modules.pi_tool_vocabulary")
local helper = require("tests.helpers.adapter_stream")

local function has(argv, token)
  return vim.tbl_contains(argv, token)
end

describe("pi harness", function()
  local original_exepath, binary

  before_each(function()
    original_exepath = vim.fn.exepath
    binary = helper.fake_binary("pi")
    vim.fn.exepath = function()
      return binary
    end
    helper.reset_path_caches()
    PiVersion._reset()
  end)

  after_each(function()
    vim.fn.exepath = original_exepath
    helper.reset_path_caches()
    PiVersion._reset()
  end)

  describe("pi_version", function()
    it("parses a release and compares it field by field", function()
      assert.same({ 1, 9, 0 }, PiVersion.parse("1.9.0\n"))
      assert.is_nil(PiVersion.parse("not a version"))
      assert.is_true(PiVersion.at_least({ 1, 2, 0 }, { 1, 2, 0 }))
      assert.is_true(PiVersion.at_least({ 2, 0, 0 }, { 1, 9, 9 }))
      assert.is_false(PiVersion.at_least({ 0, 87, 1 }, { 1, 2, 0 }))
      assert.is_false(PiVersion.at_least({ 1, 1, 9 }, { 1, 2, 0 }))
    end)

    it("treats a release it could not measure as current", function()
      PiVersion._set(binary, nil)
      assert.is_true(PiVersion.supports_mcp({}))
    end)

    it("says a measured 0.87.1 has no MCP client", function()
      PiVersion._set(binary, { 0, 87, 1 })
      assert.is_false(PiVersion.supports_mcp({}))
    end)
  end)

  describe("--no-mcp", function()
    local function old_pi()
      PiVersion._set(binary, { 0, 87, 1 })
    end

    it("is withheld from a lightweight call on a Pi that rejects it", function()
      old_pi()
      assert.is_false(has(Builder.build("hi", { lightweight = true }, nil, {}, nil), "--no-mcp"))
    end)

    it("is sent on a lightweight call where Pi has an MCP client", function()
      PiVersion._set(binary, { 1, 9, 0 })
      assert.is_true(has(Builder.build("hi", { lightweight = true }, nil, {}, nil), "--no-mcp"))
    end)

    it("is withheld from plan mode on a Pi that rejects it, which keeps the allowlist", function()
      old_pi()
      local args = Builder.permission_args({ opts = { permission_mode = "plan" }, config = {}, hook_arg = "/x.js" })
      assert.same({ "--tools", "read,grep,find,ls,web_fetch,web_search" }, args)
    end)

    it("follows ai.agents.pi.mcp.enabled = false only where it can", function()
      local config = { ai = { agents = { pi = { mcp = { enabled = false } } } } }
      PiVersion._set(binary, { 1, 9, 0 })
      assert.same({ "--no-mcp" }, Builder.mcp_args({ config = config }))
      old_pi()
      assert.same({}, Builder.mcp_args({ config = config }))
    end)
  end)

  describe("apply_env", function()
    local function env_for(opts, config)
      local env = {}
      Builder.apply_env(env, opts or {}, config or {})
      return env
    end

    it("turns on grep, find, ls and the two tools this backend adds", function()
      local enabled = vim.split(env_for().VIBING_PI_ENABLE_TOOLS, ",")
      for _, name in ipairs({ "grep", "find", "ls", "todo_write", "task" }) do
        assert.is_true(vim.tbl_contains(enabled, name), name)
      end
    end)

    it("turns nothing on in plan mode, which carries its own --tools allowlist", function()
      assert.is_nil(env_for({ permission_mode = "plan" }).VIBING_PI_ENABLE_TOOLS)
    end)

    it("drops the task tool when subagents are off", function()
      local config = { ai = { agents = { pi = { extensions = { subagents = false } } } } }
      assert.is_nil(env_for({}, config).VIBING_PI_ENABLE_TOOLS:find("task", 1, true))
    end)

    it("hands the extension the binary it must start subagents with", function()
      assert.equals(binary, env_for().VIBING_PI_BIN)
    end)

    it("serialises the resolved MCP servers for the extension", function()
      local original = PiMcpServers.resolve
      PiMcpServers.resolve = function()
        return { servers = { ["vibing-nvim"] = { command = "/run.sh", args = {}, env = {} } }, self_server = "vibing-nvim" }
      end
      local env = env_for()
      PiMcpServers.resolve = original
      assert.equals("/run.sh", vim.json.decode(env.VIBING_PI_MCP_SERVERS)["vibing-nvim"].command)
    end)

    it("registers no MCP server on a Pi without a client", function()
      PiVersion._set(binary, { 0, 87, 1 })
      assert.is_nil(env_for().VIBING_PI_MCP_SERVERS)
    end)
  end)

  describe("pi_mcp_servers exposure", function()
    it("declares the bundled server's tools directly unless configured otherwise", function()
      assert.equals("direct", PiMcpServers.bundled_exposure({}))
      local config = { ai = { agents = { pi = { extensions = { mcp_exposure = "deferred" } } } } }
      assert.equals("deferred", PiMcpServers.bundled_exposure(config))
    end)

    it("puts the exposure on the bundled server only", function()
      PiVersion._set(binary, { 1, 9, 0 })
      local resolution = PiMcpServers.resolve({ cwd = vim.fn.getcwd() }, {})
      assert.is_truthy(resolution.self_server)
      for name, server in pairs(resolution.servers) do
        assert.equals(name == resolution.self_server and "direct" or nil, server.exposure)
      end
    end)
  end)

  describe("pi_system_prompt", function()
    local original

    before_each(function()
      original = PiMcpServers.resolve
    end)
    after_each(function()
      PiMcpServers.resolve = original
    end)

    local function prompt(opts)
      return table.concat(PiSystemPrompt.args({ opts = opts or {}, config = {} }), "\n")
    end

    it("is passed through --append-system-prompt", function()
      PiMcpServers.resolve = function()
        return { servers = {} }
      end
      assert.equals("--append-system-prompt", PiSystemPrompt.args({ opts = {}, config = {} })[1])
    end)

    it("carries the background policy and the reply-block question protocol without the MCP server", function()
      PiMcpServers.resolve = function()
        return { servers = {} }
      end
      local text = prompt({ chat_bufnr = 12 })
      assert.is_truthy(text:find(require("vibing.infrastructure.adapter.modules.background_job_instructions").MARKER, 1, true))
      assert.is_truthy(text:find("vibing-question", 1, true))
      assert.is_truthy(text:find("chat buffer number: 12", 1, true))
      assert.is_nil(text:find("nvim_job_start", 1, true))
      assert.is_nil(text:find("nvim_list_windows", 1, true))
    end)

    it("names the nvim tools only when the bundled server is registered", function()
      PiMcpServers.resolve = function()
        return { servers = { ["vibing-nvim"] = {} }, self_server = "vibing-nvim" }
      end
      local text = prompt()
      assert.is_truthy(text:find("nvim_job_start", 1, true))
      assert.is_truthy(text:find("nvim_ask_question", 1, true))
      assert.is_truthy(text:find("nvim_list_windows", 1, true))
    end)

    it("is byte-identical across calls so the cached prefix holds", function()
      PiMcpServers.resolve = function()
        return { servers = {} }
      end
      assert.equals(prompt({ chat_bufnr = 3 }), prompt({ chat_bufnr = 3 }))
    end)
  end)

  describe("pi_skill_args", function()
    it("passes each existing configured directory once and skips missing ones", function()
      local dir = vim.fn.tempname()
      vim.fn.mkdir(dir, "p") -- mkdir-ok: tests root it at tempname()
      local config = { ai = { agents = { pi = { extensions = { skills = { dir, dir, dir .. "/absent" } } } } } }
      local args = PiSkillArgs.args({ opts = {}, config = config })
      local count = 0
      for index, token in ipairs(args) do
        if token == "--skill" and args[index + 1] == dir then
          count = count + 1
        end
      end
      assert.equals(1, count)
      assert.is_false(has(args, dir .. "/absent"))
      vim.fn.delete(dir, "rf")
    end)
  end)

  describe("tool vocabulary", function()
    it("maps the two tools this backend adds onto claude's names", function()
      assert.equals("TodoWrite", Vocabulary.to_canonical("todo_write"))
      assert.equals("Task", Vocabulary.to_canonical("task"))
    end)
  end)

  describe("descriptor", function()
    it("keeps the system prompt and skills off a lightweight call", function()
      local argv = Builder.build("hi", { lightweight = true }, nil, {}, nil)
      assert.is_false(has(argv, "--append-system-prompt"))
      assert.is_false(has(argv, "--skill"))
    end)

    it("puts the system prompt on an ordinary call, on both transports", function()
      assert.is_true(has(Builder.build("hi", {}, nil, {}, "/x.js"), "--append-system-prompt"))
      assert.is_true(has(Builder.build("hi", { _process_model = "duplex" }, nil, {}, "/x.js"), "--append-system-prompt"))
    end)
  end)
end)
