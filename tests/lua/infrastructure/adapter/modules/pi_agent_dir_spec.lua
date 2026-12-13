---@diagnostic disable: undefined-field
local Builder = require("vibing.infrastructure.adapter.modules.pi_command_builder")
local Fs = require("vibing.core.utils.fs")
local PiAgentDir = require("vibing.infrastructure.adapter.modules.pi_agent_dir")
local PiSkillArgs = require("vibing.infrastructure.adapter.modules.pi_skill_args")
local PiVersion = require("vibing.infrastructure.adapter.modules.pi_version")
local helper = require("tests.helpers.adapter_stream")

local function value_after(argv, flag)
  for index, token in ipairs(argv) do
    if token == flag then
      return argv[index + 1]
    end
  end
  return nil
end

local function has(argv, token)
  return vim.tbl_contains(argv, token)
end

describe("pi_agent_dir", function()
  local original_exepath, saved_env, binary

  before_each(function()
    saved_env = vim.env.PI_CODING_AGENT_DIR
    vim.env.PI_CODING_AGENT_DIR = nil
    original_exepath = vim.fn.exepath
    binary = helper.fake_binary("pi")
    vim.fn.exepath = function()
      return binary
    end
    helper.reset_path_caches()
    PiVersion._reset()
    PiVersion._set(binary, { 1, 9, 0 })
  end)

  after_each(function()
    vim.env.PI_CODING_AGENT_DIR = saved_env
    vim.fn.exepath = original_exepath
    helper.reset_path_caches()
    PiVersion._reset()
  end)

  describe("resolve", function()
    it("uses the vibing setting first and marks where it came from", function()
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "~/vibing-pi" } } } } }
      local resolved = PiAgentDir.resolve(config)
      assert.equals(vim.fn.expand("~/vibing-pi"), resolved.dir)
      assert.is_true(resolved.from_setting)
    end)

    it("prefers the setting over the environment", function()
      vim.env.PI_CODING_AGENT_DIR = "/from-env"
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "/from-setting" } } } } }
      assert.equals("/from-setting", PiAgentDir.resolve(config).dir)
    end)

    it("uses PI_CODING_AGENT_DIR when the setting is empty", function()
      vim.env.PI_CODING_AGENT_DIR = "/from-env"
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "" } } } } }
      local resolved = PiAgentDir.resolve(config)
      assert.equals("/from-env", resolved.dir)
      assert.is_false(resolved.from_setting)
    end)

    it("falls back to Pi's own default directory", function()
      local resolved = PiAgentDir.resolve({})
      assert.equals(vim.fn.expand("~/.pi/agent"), resolved.dir)
      assert.is_false(resolved.from_setting)
    end)
  end)

  describe("args", function()
    it("passes --agent-dir only when the setting is non-empty", function()
      local dir = vim.fn.tempname()
      Fs.ensure_dir(dir)
      local args = PiAgentDir.args({ config = { ai = { agents = { pi = { extensions = { agent_dir = dir } } } } } })
      assert.same({ "--agent-dir", dir }, args)
      vim.fn.delete(dir, "rf")
    end)

    it("passes no flag when only the environment or the default decides", function()
      vim.env.PI_CODING_AGENT_DIR = "/from-env"
      assert.same({}, PiAgentDir.args({ config = {} }))
      vim.env.PI_CODING_AGENT_DIR = nil
      assert.same({}, PiAgentDir.args({ config = {} }))
    end)

    it("warns once about a missing setting directory and still passes it", function()
      local dir = vim.fn.tempname()
      local original_notify = vim.notify
      local notified = {}
      vim.notify = function(message)
        table.insert(notified, message)
      end
      local ctx = { config = { ai = { agents = { pi = { extensions = { agent_dir = dir } } } } } }
      local first = PiAgentDir.args(ctx)
      local second = PiAgentDir.args(ctx)
      vim.notify = original_notify
      assert.equals(1, #notified)
      assert.is_truthy(notified[1]:find(dir, 1, true))
      assert.same({ "--agent-dir", dir }, first)
      assert.same({ "--agent-dir", dir }, second)
    end)
  end)

  describe("the argv", function()
    local AGENT_DIR = vim.fn.getcwd()
    local CONFIG = {
      ai = {
        chat = { agent = "pi", model = "local-model" },
        helpers = { agent = "pi", model = "local-model" },
        agents = { pi = { extensions = { agent_dir = AGENT_DIR } } },
      },
    }

    it("passes --agent-dir on an ordinary request", function()
      local argv = Builder.build("hello", {}, nil, CONFIG, "/x.js")
      assert.equals(AGENT_DIR, value_after(argv, "--agent-dir"))
    end)

    it("passes --agent-dir on a lightweight request too", function()
      local argv = Builder.build("hello", { lightweight = true }, nil, CONFIG, nil)
      assert.equals(AGENT_DIR, value_after(argv, "--agent-dir"))
    end)

    it("passes no --agent-dir when the setting is empty", function()
      local config = { ai = { agents = { pi = { extensions = { agent_dir = "" } } } } }
      assert.is_false(has(Builder.build("hello", {}, nil, config, "/x.js"), "--agent-dir"))
    end)

    it("passes no --agent-dir when only the environment decides", function()
      vim.env.PI_CODING_AGENT_DIR = "/from-env"
      assert.is_false(has(Builder.build("hello", {}, nil, {}, "/x.js"), "--agent-dir"))
    end)
  end)

  describe("skill completion", function()
    it("follows the resolved agent directory", function()
      local dirs = PiSkillArgs.completion_dirs({
        ai = { agents = { pi = { extensions = { agent_dir = "/opt/pi-config" } } } },
      })
      local by_path = {}
      for _, entry in ipairs(dirs) do
        by_path[entry.path] = entry.source
      end
      assert.equals("user", by_path["/opt/pi-config/skills"])
      assert.equals("user", by_path["~/.agents/skills"])
      assert.equals("project", by_path[".pi/skills"])
      assert.is_nil(by_path["~/.pi/agent/skills"])
    end)

    it("uses the default Pi skills root when nothing is configured", function()
      local dirs = PiSkillArgs.completion_dirs({})
      local paths = {}
      for _, entry in ipairs(dirs) do
        paths[entry.path] = true
      end
      assert.is_true(paths[vim.fn.expand("~/.pi/agent") .. "/skills"])
    end)
  end)

  describe("the minimum version", function()
    it("refuses a measured Pi older than 1.2.0", function()
      PiVersion._set(binary, { 1, 1, 9 })
      local ok, err = pcall(Builder.build, "hello", {}, nil, {}, "/x.js")
      assert.is_false(ok)
      local message = tostring(err)
      assert.is_truthy(message:find("1.1.9", 1, true))
      assert.is_truthy(message:find("1.2.0", 1, true))
      assert.is_truthy(message:find("https://pi.dev", 1, true))
    end)

    it("refuses an old Pi on a lightweight request as well", function()
      PiVersion._set(binary, { 1, 0, 0 })
      local ok = pcall(Builder.build, "hello", { lightweight = true }, nil, {}, nil)
      assert.is_false(ok)
    end)

    it("allows exactly the minimum", function()
      PiVersion._set(binary, { 1, 2, 0 })
      assert.is_true(pcall(Builder.build, "hello", {}, nil, {}, "/x.js"))
    end)

    it("allows a version it could not measure", function()
      PiVersion._set(binary, nil)
      assert.is_true(pcall(Builder.build, "hello", {}, nil, {}, "/x.js"))
    end)
  end)
end)
